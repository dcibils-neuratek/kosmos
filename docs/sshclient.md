<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Remote Terminal: an SSH client in a window

Diego, 2 December 2026: "create a ssh client app, inspired by
https://putty.org/index.html". Designed before it is built, as every
application is (`CLAUDE.md`, *How to work here*): this file is its feature
set and its architecture, `docs/sshclient.html` its mockup, and
`docs/sshclient-architecture.png` its diagram, drawn from
`docs/sshclient-architecture.html`. **Agreed the same day**, every decision
as recommended (Diego: "remote terminal [is] great!", "go ahead with your
recommendations"); none of it is built.

**In short.** Kosmos can already reach another machine over SSH: the `ssh`
program, typed in the Terminal, is a real terminal since 0.12.175
(`ssh.md` S8). What it lacks is everything PuTTY is loved for. There is no
list of the machines you use, so the address, port and user are typed every
time. It cannot sign in with a key. Each connection is a Terminal window of
its own with the Terminal's look. Remote Terminal is that list, a window of
tabs with one session in each, and settings kept per machine. It stands on
the same SSH Kit and VT Kit as the `ssh` program and adds no second SSH.

What it does need is new in four places, and each is something another
application wants too: a library of saved hosts, which the file transfer
client designed beside this one (`transfer.md`) could read as well; the
keyring holding this computer's key and signing with it (PuTTY's Pageant),
the same key `transfer.md` asks for; a terminal view shared with the
Terminal; and a way for the SSH Kit to hand a session's bytes to the VT Kit
without Lua in between.

---

## The name

**Remote Terminal**, recommended (*Decisions*, 1). It is what a person
would call it: a terminal on another computer. It sits beside **Remote
Screen** (`screens.md`), the VNC client, so the two read as a pair in the
launcher. "SSH" is the protocol's name and says nothing to somebody who
does not know it, and "PuTTY" is somebody else's. The file is
`user/bin/apps/remoteterminal.lua`. `remoteshell.lua` is already taken by
the server side's sessions (`ssh.md`, `sshd`), so the shorter name would
read as the same thing.

---

## Feature set

What a person can do with it. **R1** marks what is proposed for Release 1
(*Decisions*, 7); the rest comes after.

### Hosts

1. **A list of the machines you use**, each with a name you give it
   ("M700", "Home server"), shown with its address and user. Double-click
   one, or select it and press Connect, and a session opens. **R1**
2. **Add a host** with a name, an address, a port (22 unless changed) and
   a user. **Edit** and **Delete** it later. A deleted host's password, if
   one was kept, goes with it. **R1**
3. **Connect to an address** typed in the field at the top of the list,
   `diego@m700` or `diego@192.168.1.40:2222`, without saving it first. It
   is offered to be saved after it connects. **R1**
4. **Search** the list by name, address or user, as typed. **R1**
5. **Recent**: the last few connections, at the top of the list until a
   host is chosen. **R1**
6. **The machines on the network that answer SSH**, found by `_ssh._tcp`
   over mDNS, as Remote Screen's design finds `_rfb._tcp`. Later.

### Signing in

7. **The server's key is checked** every time against the keys this
   machine has kept. A new one is shown by its fingerprint, with
   *Connect and Remember* and *Cancel*. A changed one stops the
   connection with a sheet that says so in plain words and offers
   *Forget the Old Key...* for a machine that was set up again. The same
   list the `ssh` program uses, `/Home/Settings/SSH/known_hosts`, read
   through `knownhosts.lua` as `transfer.md` has it. **R1**
8. **A password**, asked in a sheet over the session only after the server
   has proved its key, as `ssh` does now. *Remember in Passwords* keeps it
   in the keyring, never in the host's file. **R1**
9. **A key.** A host is set to sign in with this computer's key. The
   private half stays in the keyring, which signs the sign-in for the
   session (*the keyring is the agent*, below). **R1**
10. **Keys**, a page in the window: **this computer's key**, one Ed25519
    key made the first time it is wanted, with its fingerprint and *Copy
    Public Key* to paste into the other machine's `authorized_keys`. The
    same key Transfer uses (`transfer.md`, decision 6). **R1**. More keys
    than one, *Make a Key...* and *Import...* of an OpenSSH private key
    file (the ones Servers wrote to `/Home/Keys` among them), with a host
    choosing which: later (*Decisions*, 5).
11. **Send this machine's public key to a host** (`ssh-copy-id`'s job):
    signed in with the password once, the key's line is added to the
    host's `~/.ssh/authorized_keys`. Later.

### Sessions

12. **A session is a tab** in a session window, named by the host and,
    when the other side sets one, the title it set. Several sessions at
    once, to the same host or to others. A tab can be dragged out into a
    window of its own. **R1** for tabs; dragging out later.
13. **A real terminal**: `vi`, `top`, `less`, `htop` and `tmux` draw as
    they do in any xterm. Arrows, Escape, function keys and Control reach
    the other side, and resizing the window tells it. **R1**
14. **Scrollback**: lines that scrolled off the top are kept, 2000 by
    default, and read with the wheel or Shift-Page Up. **R1**
15. **Copy and Paste**: a selection with the pointer is copied, as in the
    Terminal, and Paste sends the clipboard as if typed. **R1**
16. **When the connection ends**, the tab keeps what it showed, dimmed,
    with one line, "Connection closed", and *Reconnect*. **R1**
17. **Keepalive**: a message every 30 seconds (per host, or off) so a
    router does not drop a quiet session. **R1**
18. **Log a session** to a file, in `/Home/Logs` unless another folder is chosen, what the other side
    printed, as text. Started and stopped from the session's menu. **R1**
19. **Duplicate Session**, a second tab to the same host, signed in the
    same way. **R1**

### Per host

20. **Terminal**: the colour scheme (the Terminal's own list,
    `termschemes.lua`), the text size, the scrollback's length, what
    Backspace sends (Delete or Control-H), and the name the terminal gives
    the server (`xterm-256color`). **R1**
21. **Run a command on connecting** instead of a shell, `tmux attach` for
    example. **R1**

### Tunnels (later)

22. **Forward a port from here to there** (`ssh -L`): a port on this
    machine that reaches an address on the other side, open while the
    session is.
23. **Forward a port from there to here** (`ssh -R`).
24. **A SOCKS proxy through the host** (`ssh -D`), for JetSki.

### Left out

- **Telnet, rlogin and serial lines**, which PuTTY also speaks. Release 1
  takes Telnet out (`release1.md` R1-1), the `telnet` program stays for
  development, and there is no serial port driver for a person to use.
- **X11 forwarding.** There is no X server on Kosmos outside the Linux
  sandbox.
- **Agent forwarding**, which lets the other machine use this machine's
  keys. It is the one feature in this list that hands a remote machine a
  power, and it can wait until somebody asks for it.
- **Other key types and ciphers.** The SSH Kit speaks one of each, what
  OpenSSH picks first (`ssh.md`). A server that offers only RSA host keys
  is refused with a sentence saying so.

---

## Architecture

```
  Remote Terminal (Lua application)            ssh (Lua program)   the file transfer client
   |   hosts list, session tabs, sheets          |                    |
   |                                             |                    |
   +-- remotehosts.lua (new) -------------------+--------------------+  saved hosts, known keys
   +-- termview.lua (new, out of terminal.lua) - the Terminal too
   +-- prefs.lua, termschemes.lua, ui.lua (there)
   |
   +-- SSH Kit (C, there; grows) ==== bytes, in C ==== VT Kit (C, there; grows)
   |      |                                              scrollback, a C door
   |      +-- Crypto Kit (C, there)
   |      +-- Network Kit: the TCP connection
   |
   +-- the keyring (server, C; a new door `sshclient`): passwords kept, keys kept and signing
   +-- a worker (`window:ask`, nowait.md): the name looked up, the keyring asked
```

### Does something already supply this?

Every piece, asked the question the premise asks.

| Piece | What supplies it | |
|---|---|---|
| The SSH protocol: key exchange, cipher, sign-in messages, channels, `pty-req`, `window-change` | **the SSH Kit**, `user/kits/ssh/`, client side as the `ssh` program uses it (`ssh.client`, `s:password`, `s:open`, `s:resize`, `s:write`, `s:pump`) | there |
| Signing in with a key | the SSH Kit's C has it, `ssh_conn_auth_key` in `ssh_conn.c`, but its Lua door has no method for it: the client's methods are `password`, `open`, `resize` and the rest (`ssh_kosmos.c`, the `methods` table). And it takes the private seed itself. It needs a variant that asks a callback to sign, as the server's host key already does (`on_sign`). `transfer.md` needs the same change for SFTP; it is made once | **grows** |
| Keepalive | not there: the kit ignores the server's keepalive requests and sends none of its own (`ssh_conn.c`, the comment at line 640) | **grows** |
| Port forwarding | not there: `direct-tcpip` and `tcpip-forward` channels are not in the kit (`ssh.md`, *Connection*) | later |
| xterm escape sequences into a grid | **the VT Kit**, `user/kits/vt/` (`new`, `feed`, `resize`, `runs`, `cursor`, `dirty`, `key`, `title`) | there |
| Scrollback | not there: `vt.c` line 594, "3 clears scrollback: there is none". The Terminal's line view keeps 400 lines (`terminal.lua`, `SCROLLBACK`) but its grid keeps none | **grows** |
| Drawing a grid, keys to bytes, selection | the Terminal does it inside `terminal.lua` (`draw_grid`, `enter_grid`, the key handling). Lifted out whole into a library both use | **new library, moved** |
| Colour schemes | `termschemes.lua`, written "for the Terminal and for anything else that draws a console" | there |
| Known server keys | the `ssh` program reads and writes `/Home/Settings/SSH/known_hosts` in its own Lua (`known_key`, `remember`). A second copy in the app would be the defect the premise names. `transfer.md` already moves it into **`knownhosts.lua`**, and Remote Terminal uses that library | **moved**, by `transfer.md` |
| Saved hosts | nothing shared. Connect to Server keeps recent shares (`connect.lua`, through `netshares.lua`); `transfer.md` keeps its saved servers in its own preferences, `/Home/Preferences/transfer`. One library for both, `remotehosts.lua`, is proposed here (*Decisions*, 8) | **new library** |
| Passwords kept | the keyring, a kind and a door per user (`keyproto.h`: SMB, Mail, VPN, Bluetooth and the rest) | **new kind and door** |
| This computer's key, and signing with it | the keyring signs with the machine's host key for `sshd` today (`sshkeyproto.h`, `SIGN`). `transfer.md` adds a kind for this computer's own key, `KEY_KIND_SSH_ID`, that signs the same way. Remote Terminal uses that key | **grows**, with `transfer.md` |
| Making a key | `ssh.keypair` in the SSH Kit, used by Servers' *Make a key for another machine...*, which writes the private half to `/Home/Keys/<name>` in the clear | there; its output goes to the keyring |
| A name looked up, a connection made | `netstream.address` and `fs.connect`, as `ssh.lua` does it | there |
| Reading the connection from C | the Network Kit's C door, `user/kits/network/netclient.h`: a connection's bytes in a ring the stack shares (`tcpring.h`), used by the SMB Kit, `smbd` and `tiles` | there |
| Waiting without stopping the window | `window:ask` (`nowait.md`, agreed today; `threads.md` step 8) | agreed, not built |
| Log files | `files.lua` and `fs.write` | there |
| Finding hosts on the network | mDNS, as `screens.md` plans for `_rfb._tcp` (not checked against the code) | later |

### `remotehosts.lua` - saved hosts, a new library

One door for every application that reaches another machine by a name a
person gave it: Remote Terminal, the `ssh` program, and the file transfer
client. Lua, because it is names and small files.

- **A host is a file** in `/Home/Settings/Hosts/`, one per host, written
  with `prefs.lua`: its name, address, port, user, how it signs in (the
  password, or a key by its fingerprint), and its terminal settings. No
  secret is ever in it. A file per host means Tracker can show them and
  a double-click on one opens a session (*Decisions*, 3).
- **Recent connections**, the last ten, in one file beside them.
- **Known server keys are not in it.** They are `knownhosts.lua`'s, as
  `transfer.md` has it: moved out of `ssh.lua` with the file's format
  kept, so a file written today still reads, and used by `ssh`, the file
  server and Remote Terminal alike.
- `ssh diego@m700` keeps working, and `ssh m700` would open a saved host
  by its name.

Which protocols a host is used with is the caller's business: the file
transfer client reads the same file and uses the address, port, user and
sign-in, and ignores the terminal settings.

### The keyring: a new kind and a new door

**Passwords** are a new kind, `KEY_KIND_SSH`, through a new door,
`sshclient`, held by Remote Terminal and by the Terminal, which only hands
it to `ssh` (*Decisions*, 8; the Terminal's added by Diego on 3 December
2026, so `ssh` there signs in with this computer's key and `ssh --key`
prints it). GET and PUT
for (host, user), as Mail's door does for an account. The same door answers
for this computer's key, below. Passwords lists them under a new kind, *SSH*, where
they are forgotten like any other.

**Keys: the keyring is the agent.** PuTTY's Pageant holds private keys in
a process of its own and signs for whoever asks, so a key is unlocked once
and never handed out. Kosmos has that process already. The `ssh` door
signs the exchange hash with the host key and hands `sshd` only the public
half (`ssh.md`, S3). `transfer.md` (decision 6) gives this computer a key
of its own for signing in elsewhere, `KEY_KIND_SSH_ID`, made once and
signed with in the same way. Remote Terminal asks the keyring for:

- the **public half** of this computer's key, made if there is none yet;
- a **signature** over 32 to 512 bytes, the part of a `publickey` sign-in
  RFC 4252 says is signed.

Later, if Diego wants more than one key (*Decisions*, 5): `MAKE` a named
key, `IMPORT` an OpenSSH private key file (Ed25519, unencrypted, the shape
`ssh_private_file` writes), `KEYS` to list them, `SIGN` with one named by
its fingerprint, and `EXPORT`, asked for with the user's password as
Passwords' Show is.

So the private half of a key never enters Remote Terminal's process. A
bug in it, or in anything it links, can ask for a signature while it runs
and cannot carry the key away. For the SSH Kit this is `s:sign_in_key(user,
pub, signer)`, where the kit builds the signed part, asks the keyring
through the binding, and sends the result: the server's `on_sign` turned
around.

Keys stay **Ed25519 only**, which is what the kit and the keyring speak.
An RSA or ECDSA key file is refused on import, saying which type it is.

### `termview.lua` - the terminal view, out of the Terminal

The Terminal draws a VT Kit grid, turns keys into what a terminal sends,
and handles a resize, all inside `terminal.lua` (`draw_grid`,
`enter_grid`, `leave_grid`, the key handling around `grid.raw`). Remote
Terminal needs exactly that, plus scrollback and selection. So it is lifted
out into `user/lib/termview.lua`, a widget in the UI kit's shape: it is
given a VT Kit terminal and a scheme, draws it, reports keys as bytes and
a new size as rows and columns. The Terminal then uses it for its grid,
which is one copy, and the Terminal gains scrollback and selection in its
grid for nothing.

### Why a window of its own, and not the Terminal with `ssh` in it

The thinnest Remote Terminal would be a list that opens a Terminal window
running `ssh -p 2222 diego@host`. It was weighed and it is not
recommended (*Decisions*, 2):

- **The bytes would cross three times.** `ssh` gets a session's output as
  a Lua string event (`ev.text` in `ssh.lua`), writes it to its console,
  and the console protocol carries it in messages of at most 1024 bytes
  (`CON_TEXT_MAX` in `conproto.h`), each a Lua string again in the
  Terminal, before `vt:feed`. For a `cat` of a large file that is a
  stream as message payloads, the thing `CLAUDE.md` says never to do.
- **Tabs, per-host colours and text size, Reconnect, logging and the key
  sheets** would each need a way for the list to tell a Terminal window
  what to do, which the Terminal does not have and nothing else wants.
- **A password sheet** is a sheet in a window. In the Terminal it is a
  prompt in the grid, which is what `ssh` does today and what PuTTY's
  window does better.

In its own window the SSH Kit and the VT Kit are in one process, and the
bytes can go from one to the other in C.

### The busiest path: output pouring in

A `top` refreshing, a build's log, `cat` of a large file. Today, in
`ssh.lua` and the Terminal, a session's output goes:

1. The network stack to the Network Kit's connection. The SSH Kit's
   `pump` calls the connection's `read` through Lua and gets a Lua string
   of up to 64 KB (`l_pump` in `ssh_kosmos.c`), copies it into a C
   buffer, and frees nothing until the collector runs.
2. The kit decrypts (ChaCha20-Poly1305, the Crypto Kit's), counts the
   channel window, and makes each channel's data **a Lua string** in a
   `data` event.
3. In Remote Terminal, that string is fed to the VT Kit.
4. On the next frame the view draws every row of the grid from `runs`,
   which is a Lua table of Lua strings a row (`draw_grid`).

Steps 1, 2 and 4 make garbage at the rate the output arrives. Two changes,
both in C, take it out:

- **The SSH Kit feeds the VT Kit itself.** A session's channel is bound to
  a VT Kit terminal (`s:bind(chan, vt)`), and the kit calls
  `vt_feed()` in C with the decrypted bytes. The VT Kit exports that one
  function in `vt.h` for it. No Lua string is made for a session's
  output; Lua is told only that the grid changed. (For a log being
  written, the bytes are also appended to a region the log is written
  from, never a string.)
- **Only the rows that changed are drawn.** The VT Kit already says which
  (`dirty`). The view draws those, and a frame where nothing changed draws
  nothing.

Step 1's Lua string per read can go too. The Network Kit already has a C
door, `netclient.h`, where a connection's bytes sit in a ring shared with
the stack (`tcpring.h`); the SMB Kit reads that way. The SSH Kit's
binding reads through Lua only because it is handed the Lua connection
object. Whether a Lua connection can hand its ring to a kit was not checked
for this document (*Decisions*, 6). `transfer.md` already puts SFTP on
`netclient.h`, inside the file server.

**Where the time goes then**, at 2 MB of output a second: ChaCha20 and
Poly1305 over every byte (vector code, there for WireGuard), the VT Kit's
parser (a loop over bytes in C), and drawing the changed rows. The window
draws at most once a frame however much arrived, so a flood costs one
frame's drawing however many packets it came in. The channel window is 2 MB
(`SSH_WINDOW`), so a server can be that far ahead before the kit makes it
wait. **None of this is measured**; it is measured on the M700 when built,
against `ssh` in the Terminal doing the same `cat`.

### The other busy path: a key typed

A key is a key event in the window's loop, turned into bytes by the view
(the VT Kit's `key`), and written to the channel: encrypted and sent at
once (`s:write`). The echo comes back as output, above. The time a person
feels is the network's round trip plus **how soon the window looks at the
connection again**. `ssh.lua` looks every tick. Remote Terminal looks
every frame, and better, is woken when bytes arrive, if the window's loop
can wait on the connection (`netstream.lua`: "whoever holds it waits on
`stream.conn` with everything else it is waiting on"). How that wait joins a window's loop was not checked for this
document; it is step T2's first question.

### Nothing waits in the window

`nowait.md`, agreed today: a window never waits on a server. Remote
Terminal has four waits, and each goes to the window's worker through
`window:ask`:

- **the name looked up** (`netstream.address`), which can take seconds
  for a name that does not exist;
- **the connection made** (`fs.connect`), which returns at once and goes
  on in the background (`netstream.lua`, "a connection is made at once");
- **the keyring asked** for a password or a signature. A short local call,
  but a call to a server all the same;
- **the log written**, a file write a frame at most.

The key exchange is not a wait: the kit is stepped from the loop with
whatever has arrived. While a session connects, its tab shows the host's
name and "Connecting..." under it, and the window draws and takes keys the
whole time. Remote Terminal therefore comes after `window:ask` is built,
or is its second user.

### What is C and what is Lua

- **C**: the SSH Kit (its client key sign-in, keepalive and the binding to
  the VT Kit are new), the VT Kit (scrollback and the `vt_feed` door are
  new), the keyring (the `sshclient` door and its signing), the Crypto
  Kit (unchanged).
- **Lua**: the application, `remotehosts.lua`, `termview.lua`. Lists,
  sheets, settings files and the choice of what to draw, none of it a
  loop over bytes.

### What travels where

- **In a message**: every request to the keyring (a password of at most
  128 bytes, a 32-to-512-byte part to sign and its 64-byte signature),
  each one-shot.
- **Never as a message payload**: a session's output. It stays in the
  kit's buffer and goes to the VT Kit in C, and to a log through a
  region.
- **In Lua at all**: keys typed (a few bytes at a time), pasted text, the
  window title the server set. All one-shot and small.

---

## Steps

Each leaves a permanent test.

- **T1. `remotehosts.lua`**, and `knownhosts.lua` if `transfer.md` has not
  built it yet, with `ssh` on both. Held by host tests of their own and by
  `x86-ssh` unchanged.
- **T2. The SSH Kit grows**: keepalive (`keepalive@openssh.com`), the
  binding of a channel to a VT Kit terminal, the client's key sign-in
  through a signer (shared with `transfer.md`'s T-steps, built once), and
  the connection read through `netclient.h`. Held in `tools/test_ssh.c`
  against OpenSSH, both the key sign-in and a 64 MB output fed straight to
  a terminal.
  **Built**, but for `netclient.h`: `ssh_conn_keepalive` sends
  `keepalive@openssh.com` from a signed-in client and counts the ones still
  unanswered; `ssh_conn_auth_signer` signs in with a key whose private half
  the connection never holds, asking a signer for the signature (the
  `sshclient` door in the Lua door); and `s:bind(chan, vt)` feeds a
  channel to a VT Kit terminal in C, answering its replies, with `s:log`
  laying the same bytes in a region for Log to File. `test_ssh.c` holds all
  three against OpenSSH: the key let in through a signer asked once, three
  keepalives answered, 64 MB of `perl` output fed to a 24 by 80 terminal
  with 2000 lines kept, and a signer that refuses as a sign-in refused - 197
  checks. Decision 6 is left for after it is measured: whether a connection
  opened from Lua can hand its ring to the kit was not checked.
- **T3. The VT Kit grows** scrollback and `vt_feed`, held in
  `tools/test_vt.c`.
  **Built**: `vt_init_lines` keeps a ring of lines scrolled off the top of
  the main screen (never the alternate one, and never from a region below
  the top), `vt_line` reads them with negative rows, ED 3 clears them, and
  `vt_input` is the C door the SSH Kit feeds. From Lua, `vt.new`'s fifth
  argument is the scrollback's length, and `t:scrollback()` says how many
  lines are kept and how many were ever pushed. 414 checks.
- **T4. The keyring's `sshclient` door**: passwords kept, and this
  computer's key made and signed with. Held in `x86-sshd` by a sign-in
  from the guest to its own `sshd` with that key.
  **Built in the keyring** (`keyring.c`): kinds `KEY_KIND_SSH` (a password
  under `ssh://address:port`) and `KEY_KIND_SSH_ID` (this computer's seed,
  made from the machine's entropy the first time it is asked for, and
  never revealed); the door speaks `keyproto.h` for passwords and the
  `SSHID_OP_PUBLIC` / `SSHID_OP_SIGN` shape in `sshkeyproto.h` for the key.
  The SSH Kit's `s:sign_in_key`, `ssh.identity`, `ssh.password`,
  `ssh.keep_password` and `ssh.forget_password` use it; Remote Terminal and
  `ssh` sign in with it. Init granting the door as `sshclient_door` is the
  main session's, and the sign-in is held by `x86-remoteterm` (below)
  rather than `x86-sshd`.
- **T5. `termview.lua`**, out of the Terminal; the Terminal on it, `x86-vt`
  unchanged.
  **Built**: the grid's drawing, its keys, the scrollback read with the
  wheel and Shift-Page Up, a selection with the pointer, Select All and
  Copy, in `user/lib/termview.lua`; the Terminal's grid and Remote
  Terminal's sessions both stand on it, and the copy in `remoteterm.lua` is
  gone.
- **T6. Remote Terminal**: the list, a session in a tab, the sheets. A
  suite of its own, `x86-remoteterminal`, connecting to the guest's own
  `sshd` as `x86-ssh` does: a new host key accepted, a password, a key,
  `vi` drawn and compared, a resize, a connection closed and Reconnect.
- **T7. Passwords shows the *SSH* kind.** **Built**: *Remote Terminal*
  for the passwords, and *This computer's key*, listed and never shown.
  Remote Terminal ticks *Remember in Passwords* on its password sheet,
  keeps the password once the server has let it in, tries it first the next
  time, and forgets it with the host. Its keepalive (every host's
  `keepalive` seconds, the session ended after four unanswered), Log to
  File in `/Home/Logs`, This Computer's Key... with *Copy Public Key*, and
  the app's own icon, `remoteterm`, arrived with it. `run_remoteterm.py`
  holds each.
- **T8. Built to the drawing**, 3 December 2026, after Diego found
  Transfer built to the outline of its page: "all the new apps need to
  match the design language and specs as we agreed on the mokcups, all the
  detail needs to be implemented". Every view of `sshclient.html` was put
  beside the window QEMU shows and the differences built:
  - **Two windows, as the drawing has them**, each a process of
    `remoteterm.lua`: *Remote Terminal*, the hosts, and *Remote Sessions*
    (`remoteterm --session host:M700`), the terminals. They talk through
    `/Running` by properties - `open`, `show`, `disconnect` and `sessions`
    of Remote Sessions, `edit` and `raise` of Remote Terminal - every one
    through the window's worker, so neither waits on the other; a second
    Remote Sessions started hands its host to the first and ends. The hosts
    window reads `sessions` every two seconds for its dots and its Open
    sessions card. It was one window with Hosts as its first tab.
  - **The hosts**: the address field and Connect, a search with its icon,
    each host a row with its icon on a tile, its name, where it is in the
    monospace face and a green dot while a session is open; Recent under
    them; New Host... and Keys at the foot. On the right, the host's icon
    on a large tile, its name and address, Edit... and Connect; its
    settings in a card; and Open sessions, each with Show and a red
    Disconnect.
  - **Keys**, a page of the hosts window with Hosts and Keys at the side:
    this computer's key with Copy Public Key, and the hosts that sign in
    with it. It was a sheet, This Computer's Key....
  - **A host's settings** in one sheet with two tabs. Connection: name,
    address, port and user in a card, then Sign in - Password or Key, the
    key, *Keep the connection alive* as a switch, and the command to run.
    Terminal: colours with the scheme's swatch, text size, lines kept and
    what Backspace sends. Delete Host... red, at the left of the foot.
  - **The session window** on the terminal's dark ground: a dot of its
    state on each tab and a "+" after them; "Connecting to..." dim at the
    top of the screen until it signs in; a session that ended keeps its
    grid dimmed under a pill with its dot, its words and Reconnect; the
    key and password sheets as drawn, the fingerprint in a sunken box, a
    changed key's old one struck through. The menu is the drawing's: New
    Session..., Duplicate Session, Reconnect, Copy, Paste, Clear
    Scrollback, Log to File..., Settings..., Disconnect.
  - **What the kit took** (`ui.lua`): a sidebar row's `sub` and `tile`,
    the sidebar published to scripts as a list; tabs with a `light` dot,
    a `plus` and colours of their own, and `flat` tabs for a sheet; a
    sheet's `group`, `text`, `box`, `line`, `tabs` and `page`, an `icon`
    and `warn` on its title, and foot buttons `left` and `stop`; a `stop`
    button; a `struck` label; a header's and an icon button's own colours;
    `ui.tile_colour`. `automate.lua`'s `choose` picks a list's row. The
    two new host fields, `text_px` and `lines`, are `remotehosts.lua`'s.
  - **Where it differs from the page, and why**: a host's icon is chosen
    from its address - a computer's screen for a `.local` name, a terminal
    for an address on this network, a globe for one on the internet -
    because a host has no field for it; this computer's key says its
    fingerprint without "made 1 December", which the keyring does not keep;
    and Select All is the keyboard's (and a script's press on the session),
    not the menu's, which the drawing leaves out.
- Later: more keys than one and Import, tunnels, `ssh-copy-id`, hosts
  found on the network, a tab dragged out.

---

## Decisions for Diego

**All eight taken as recommended**, 2 December 2026.

1. **The name.** *Recommended*: **Remote Terminal**, beside Remote
   Screen, filed under **Internet**. *Alternatively*: **SSH**, the word
   people who use it already know.
2. **Its own window, or the Terminal with `ssh` in it.** *Recommended*:
   **its own window**, with tabs, the session drawn by a terminal view
   shared with the Terminal (`termview.lua`), and the SSH Kit feeding the
   VT Kit in C. *Alternatively*: a list that opens Terminal windows
   running `ssh`, smaller to build, with no tabs or per-host look, and a
   session's output through the console in 1 KB messages.
3. **Where saved hosts live.** *Recommended*: **a file per host** in
   `/Home/Settings/Hosts/`, read through `remotehosts.lua` by Remote
   Terminal, `ssh` and the file transfer client. *Alternatively*: one
   settings file holding the whole list, simpler, with nothing for
   Tracker to show.
4. **Passwords.** *Recommended*: **kept in the keyring when the person
   ticks *Remember in Passwords***, a new kind *SSH*. *Alternatively*:
   never kept, keys only for anyone who does not want to type.
5. **Keys.** *Recommended*: **this computer's one key in the keyring,
   which signs**, the key `transfer.md` decision 6 recommends, so the
   private half never enters an application; several named keys and
   Import of a file from `/Home/Keys` later, when somebody needs a second
   key. *Alternatively*: several keys from the start, which is what PuTTY
   and Pageant offer; or key files in `/Home/Keys`, read by the app when
   it signs in, which any program that can read `/Home` can read too.
6. **The SSH Kit reading the connection through `netclient.h`**, the
   Network Kit's C door, so no Lua string is made per read.
   *Recommended*: **in T2**, if a connection opened from Lua can hand its
   ring to the kit (not checked); otherwise after it is measured.
   *Alternatively*: keep the Lua read, which works today.
7. **What is in Release 1.** *Recommended*: **after R1's must-haves, in
   it if there is room**, with the features marked R1 above: hosts,
   sign-in by password and key, tabs, scrollback, copy and paste,
   keepalive, logging, Reconnect. Tunnels and the rest after. Release 1
   promises "the terminal" among the everyday applications (`release1.md`
   section 1), and a stranger who uses Linux servers will look for this.
   *Alternatively*: parked with the other new applications in section 5.
8. **Shared with the file transfer client.** `transfer.md` already shares
   `knownhosts.lua`, this computer's key and the SSH Kit's client changes
   with this design. Two things it keeps apart: its saved servers live in
   its own preferences, and its passwords are held by the file server, which
   is who connects there. *Recommended*: **saved hosts in
   `remotehosts.lua` for both**, so a host saved in one is there in the
   other; passwords stay with whoever connects, each through its own
   keyring door, so a bug in one cannot read the other's. *Alternatively*:
   each keeps its own list.
