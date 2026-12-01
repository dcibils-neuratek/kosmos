# SSH for Kosmos: a server and a client, and a terminal for vi

Diego, 30 November 2026: "Can we do ssh client and server so we stop using
Telnet at some point?", and "Yes" to its design first. Written the same
day, and **agreed on 30 November** with three decisions changed (4, 5
and 6, below); nothing here is built yet. The diagram is
`docs/ssh-architecture.png`, drawn from `docs/ssh-architecture.html`.
There is no window to draw: the server is a program with a row in the
Servers window that exists already, and the client runs at the prompt and
in the Terminal.

**In short.** Telnet sends everything in the clear - the password L5 makes
it ask for, and every command after it - so anyone who can watch the
network reads both. SSH encrypts the whole conversation and proves to the
client which machine it reached. Kosmos would get **one SSH Kit, in C, that
both ends use**: `sshd`, which serves this machine's command line and its
files, and `ssh`, which reaches another machine's from here. The Mac needs
nothing new: its own `ssh`, `scp` and `sftp` talk to `sshd`. Telnet
stays beside it (*Decisions*, 5).

It is a **modern subset**, not all of SSH: one key exchange, one cipher,
one host key type, a password or a key to sign in, a shell, a command, and
SFTP for files, and a real terminal at the other end, so `vi` works.
Every protocol choice is what OpenSSH on the Mac picks first,
so nothing has to be configured on either side. Most of the cryptography
is already in the Crypto Kit, put there for WireGuard: X25519, ChaCha20
and Poly1305. What is new is **Ed25519**, built on 30 November (S1).

**The hard part is not the protocol. It is being sure it is secure.** A
cipher that uses the wrong nonce, or a signature checked over the wrong
bytes, still connects. So every layer is held to published test vectors on
the host before it meets a network, and then to OpenSSH itself in a suite.
"It connected" is not evidence - the roadmap has said so since SSH was an
idea.

---

## Feature set

What a person can do with it:

1. **Reach this machine's command line from another computer, encrypted**:
   `ssh diego@m700` from the Mac, the password asked, and the Kosmos
   prompt - the same shell Telnet gives today, with `cd`, `pwd` and every
   program, and Control-C reaching the one running.
2. **Run one command and get its output and exit code back**:
   `ssh diego@m700 profile 30`. What `kosmos_telnet.py run` does now, and
   what the harness and this session use every day.
3. **Copy files both ways** with the Mac's own `scp` and `sftp`, which
   speak SFTP underneath since OpenSSH 9: `scp build.img diego@m700:/Home/`,
   or a whole folder with `-r`. What `get` and `put` do now, in base64 over
   Telnet.
4. **Sign in with a key instead of the password.** The Mac's public key
   (`~/.ssh/id_ed25519.pub`) added once; every connection after is let in
   without typing anything. What a script and the harness want.
5. **Know it is this machine.** The first connection shows the machine's
   key fingerprint; the Mac remembers it, and warns if it ever changes.
   The fingerprint is shown in Preferences' Lock page, *Over the network*,
   to compare.
6. **Reach another machine from Kosmos**: `ssh user@server` at the prompt
   or in the Terminal - another Kosmos machine, a Linux server, the Mac.
   **In the Terminal it is a real terminal** (*Decisions*, 6): `vi`, `top`
   and `less` on the other side draw as they do in the Mac's Terminal, the
   arrows and Escape reach them, and resizing the window tells them. At the
   machine's own prompt it is line by line.
7. **See who is connected, and end it** - the Servers window's Command
   line row, as Telnet's sessions are shown today: the address, the
   program running, and Disconnect. A banner when a session begins.
8. **Turn it on and off** in the Servers window, on port 22; and on a
   development stick or a network boot by the boot word, as `telnetd` is.

---

## Architecture

```
  the Mac: ssh, scp, sftp                 Kosmos: ssh (the client)
        |  TCP 22                               |  TCP, out
        v                                       v
  sshd (Lua program) --- SSH Kit (C) ---- ssh (Lua program)
     |    |    |            |
     |    |    |            +-- Crypto Kit (C): X25519, ChaCha20, Poly1305,
     |    |    |                SHA-256, and new: Ed25519 (on BearSSL's SHA-512)
     |    |    +-- the shell's sessions: remoteshell.lua (from telnetd)
     |    +-- SFTP: the namespace, as every program reaches files
     +-- the keyring: `login` (the password, L5), `ssh` (the host key,
         the keys let in)
```

### The SSH Kit - `user/kits/ssh/`, C, new

**One door, `use("/Kosmos/Kits/ssh")`, two users.** Everything that is
bytes: the version line, the binary packet protocol, the key exchange, the
cipher, the MAC, user authentication's messages, channels and their
windows, and SFTP's packets. **It does no I/O**: it is handed the bytes
that arrived and answers the bytes to send, as `httpc.h` is stepped - so
the same code runs in `sshd`, in `ssh`, and on the Mac in a host test
against recorded conversations, which is what makes it testable at all.

- **Transport (RFC 4253)**: version exchange, `KEXINIT`, the binary packet
  protocol, key derivation, and a rekey after a gigabyte or an hour, as
  OpenSSH does.
- **Key exchange**: `curve25519-sha256` (RFC 8731) only. X25519 is the
  Crypto Kit's; the exchange hash is SHA-256, the Crypto Kit's.
- **Cipher**: `chacha20-poly1305@openssh.com` only - an AEAD, so there is
  no separate MAC to choose. It is ChaCha20 with a 64-bit counter and
  nonce, which is the Crypto Kit's IETF ChaCha20 with the nonce's first
  word zero: no second copy of ChaCha20.
- **Host key**: `ssh-ed25519` (RFC 8709), signed with the machine's key.
- **User authentication (RFC 4252)**: `password`, checked by the keyring
  on its `login` door - the same CHECK, the same per-address waits and the
  same thread (`secret:send_later`) Telnet uses from L5 - and
  `publickey`, an Ed25519 key in the keyring's list.
- **Connection (RFC 4254)**: `session` channels, with `shell`, `exec` and
  `subsystem sftp`; `pty-req` and `window-change` accepted and noted - a
  Kosmos console is lines, not a terminal grid; `env` refused. No port
  forwarding, no agent forwarding, no X11.
- **SFTP, version 3** (draft-ietf-secsh-filexfer-02, what OpenSSH speaks):
  the packets only. What they mean - a path opened, read, listed - is
  `sshd`'s, through the namespace.

### The Crypto Kit - `user/kits/crypto/`, C, one addition

- **Ed25519** (RFC 8032), `ed25519.c`: `ed25519_public`, `ed25519_sign`
  and `ed25519_verify`. **Built on 30 November (S1)**, on what was there:
  - **X25519's field arithmetic**, moved out of `crypto.c` into
    `fe25519.h` so both curves include the one copy;
  - **BearSSL's SHA-512**, `br_sha512_*`. This said a SHA-512 would be
    written beside the kit's SHA-256, on the belief that BearSSL is linked
    only where TLS is. It is in every image - SMB's 3.1.1 already hashes
    with it, and the kit's own header lists it among what is called
    directly - so a second one would be the copy the premise calls a
    defect.

  Strict as RFC 8032 has it: an `S` not below the group's order, and a
  public key or an `R` not below the prime, are refused. Held in
  `tools/test_crypto.c` to RFC 8032's three vectors, a fourth signed by
  OpenSSL 4.1 over 300 bytes, and five forgeries refused; its two
  controls - the strict-S check taken out, `2d` made `d` - each fail it.

### `sshd` - `user/bin/programs/sshd.lua`, Lua, new

What `telnetd` is, over SSH: a program the shell or the Servers window
starts, `netprogram.lua` for the port and the Servers row, and one loop
for every connection. Each connection is an SSH Kit state; the bytes are
the kit's from the socket to the channel, and only a channel's *text* - a
line typed, a line printed - is a Lua string, as it is in `telnetd` today.

**The sessions are `telnetd`'s, moved into a library** -
`user/lib/remoteshell.lua`: a console per session that its programs are
handed as `/Devices/console`, `cd` and `pwd`, a program started and its
exit code said, Control-C as the console's interrupt. `telnetd` uses it
until it goes; `sshd` uses it after. A second copy of that code would be
exactly what the premise calls a defect.

**SFTP** is answered in `sshd` against the namespace, so it reaches
exactly what a program at the prompt reaches - `/Home`, `/Kosmos`
read-only, `/Drives` - and nothing it was not handed. A file's bytes go
from the namespace into a region and from the region to the kit, never as
a Lua string (`CLAUDE.md`: bytes never cross Lua between C stages).

**`kosmos: needs network login ssh`**: the `login` door, as `telnetd`
has it, and the keyring's new `ssh` door.

### The keyring - `user/servers/keyring.c`, C, a new door

**`ssh`**, to `sshd` alone (`ssh_grant`), as `vpn` is to `wgd`:
- the machine's **host key**, made on its first start and kept in
  `/Keyring/ssh-host-key`, **outside the password's seal** (*Decisions*,
  4), so a machine answers SSH from its first second. It still never
  leaves the keyring: `sshd` asks it to *sign* the exchange hash, and is
  handed the public half only. `/Keyring` is reached through diskfs's
  second door, which only the keyring holds, so no program can read the
  key; whoever has the disk can, as with the machine key beside it and
  OpenSSH's `/etc/ssh`;
- the **keys let in**: a list of Ed25519 public keys, each with a name,
  added and removed from Preferences' Lock page or by `ssh-keys add`.

**A sealed keyring still answers SSH.** The host key is outside the seal,
the keys let in are public keys and kept beside it, and a password is
checked against the lock file, which is how the lock screen opens a sealed
keyring already. So a machine nobody has signed into at the keyboard - a
network boot, a machine at the lock - can be reached at once.

### `ssh` - `user/bin/programs/ssh.lua`, Lua, new

The client: `ssh [-p port] user@host [command]`. A connection through the
Network Kit, the SSH Kit on it, the password asked without echo and
handed to the kit as a `crypto.secret()` - it arrives from the console as
a Lua string, as Telnet's does in `telnetd` (`login.md`, *One place where
Lua does hold the password*), and is dropped - and the server's key checked against
`/Home/Settings/SSH/known_hosts` - asked about the first time, refused if
it changed. In the Terminal it is a terminal, through the VT Kit (below); at
the machine's own prompt, a line typed goes as a line and what comes back
is printed.

### A terminal in the Terminal - the VT Kit, `user/kits/vt/`, C, new

`vi` on the other side writes escape sequences - move the cursor, clear a
line, switch to the alternate screen, reverse video - and reads keys one at
a time. Three things here make that work, and each is something another
program wants too:

- **The VT Kit**: a parser of xterm's escape sequences (the subset
  `xterm-256color` names and `vi`, `top`, `less` and `htop` use - ECMA-48's
  CSI, the DEC private modes, SGR's colours) into a grid of cells, each a
  character, two colours and attributes, with a cursor, scrolling regions
  and an alternate screen. Bytes in, a grid out, no drawing: so it is held
  to recorded sessions on the Mac (`tools/test_vt.c`), and a local
  full-screen program - a `top` of Kosmos's own, an editor - can use the
  same one later.
- **The Terminal draws the grid** when a program asks for it, from the VT
  Kit's cells, a character a cell in the font it already uses; the line
  view stays for everything else. The drawing is C's: the Terminal draws
  the rows that changed.
- **The console says its size**: `CON_OP_SIZE` in `conproto.h`, rows and
  columns, and a pulse when the window is resized, which `ssh` sends on as
  `window-change`. The keys need nothing new: `CON_OP_RAW` already hands a
  program every byte typed, escape sequences included (`docs/shell.md` S4).

`ssh` asks the server for a pseudo-terminal named `xterm-256color` with the
window's size, puts the Terminal in its grid, and passes bytes both ways
untouched. **`sshd` is the other way round**: a Kosmos program prints lines,
so a Mac's terminal shows them as they are, and `pty-req` is accepted and
its size noted.

### What is C and what is Lua

**C**: everything that is a byte - the SSH Kit, the primitives, SFTP's
packets, the keyring's signing, the VT Kit's parser and grid. **Lua**: the two programs, which decide
who is let in and what a session runs - as `telnetd` and `wgd`'s window
are Lua above their kits.

### The busiest path: a file copied to Kosmos with `scp`

1. The Mac sends SFTP `WRITE`s of 32 KB, each in a channel packet,
   encrypted. A packet arrives in the socket's buffer - the Network Kit's,
   in C.
2. `sshd` hands the kit the bytes: decrypted in place (ChaCha20,
   Poly1305 checked first), the channel window counted, the SFTP packet
   parsed. **All C.** The kit answers "a write of N bytes at offset O of
   handle H", with the bytes in its own buffer.
3. `sshd` writes them to the file from a region the kit filled, as
   `regions.lua` writes a file today, never making them a Lua string, and
   asks the kit for the `STATUS` reply.

**Where the time goes**: ChaCha20-Poly1305 - the Crypto Kit's, already
vector code for WireGuard - and the disk. Lua sees one call per 32 KB,
not a loop over bytes. Measured on the M700 when it is built, against
`get` over Telnet, which is base64 through Lua strings today.

---

## Decisions

Diego answered on 30 November: 1, 2, 3, 7 and 8 as recommended; 4, 5 and
6 as below, each written into the design above.

1. **Our own SSH, or a port of Dropbear?** *Recommended*: **our own**, in
   the shape above. Dropbear is small and proven, but it is built around
   `fork` and a pseudo-terminal for every session, which Kosmos rules out
   (`design.md` §17), so porting it means rewriting the half that matters
   here. Its algorithms are the easy half and are mostly in the Crypto Kit
   already. *Alternatively*: Dropbear, with its session code replaced.
2. **The host key's type.** *Recommended*: **Ed25519**, which OpenSSH
   prefers, new in the Crypto Kit and held to RFC 8032. *Alternatively*:
   ECDSA P-256, which BearSSL has - nothing new to write, a key type
   OpenSSH still accepts, and the TLS Kit linked into `sshd`.
3. **Signing in.** *Recommended*: **the machine's password and keys,
   both**; with keys added, the password can still be used, as macOS has
   it. *Alternatively*: keys only, once one is added.
4. **A machine whose keyring is sealed.** *Recommended*: SSH waits for
   the first unlock. **Diego: no** - a machine answers SSH from its first
   second. So the host key is kept outside the password's seal, in
   `/Keyring`, which no program can reach - better than the file in
   `/Home` the alternative offered, which every program could read.
   Whoever has the disk can read it, as with OpenSSH's `/etc/ssh`.
5. **When Telnet goes.** *Recommended*: after SSH passes every suite that
   uses Telnet today. **Diego: no** - Telnet stays. `telnetd`,
   `kosmos_telnet.py` and its row in the Servers window are kept beside
   SSH, started as they are today, and nothing is planned to remove them.
6. **The client's terminal.** *Recommended*: lines. **Diego: no**, "i want
   vi to work as well". So the Terminal becomes a terminal: the VT Kit, a
   grid in the Terminal and the console's size (*A terminal in the
   Terminal*, above), step S7.
7. **The port.** *Recommended*: **22**, and the Servers window's field to
   change it, as Telnet's has.
8. **The user name.** *Recommended*: **the person's user name (D16)**, so
   `ssh diego@m700`; any other name is refused as a wrong password is,
   saying nothing about which part was wrong. Several people
   (`multiuser.md`) give each their own.

---

## Steps

Each leaves a permanent test, and each layer's vectors pass before the
next is written.

- **S1. Ed25519** in the Crypto Kit, on BearSSL's SHA-512, held to RFC
  8032's vectors in `tools/test_crypto.c`. **Built on 30 November.**
- **S2. The SSH Kit's transport**: version exchange, the binary packet
  protocol, `curve25519-sha256`, `chacha20-poly1305@openssh.com`, key
  derivation, strict kex. **Built on 30 November** (`user/kits/ssh/ssh.c`,
  `user/include/ssh.h`). This said a recorded conversation and values
  printed by `-vvv`; OpenSSH prints neither the exchange hash nor the keys,
  so `tools/test_ssh.c` talks to OpenSSH itself instead, both ways - the
  Mac's `/usr/bin/ssh` to the kit's server, and the kit's client to
  `/usr/sbin/sshd` run as this user on a port of its own - which checks the
  same things harder: a wrong hash is OpenSSH's "incorrect signature", a
  wrong key its MAC error. In memory, against itself: rekeys from either
  side with packets crossing them, a flipped byte, a replay, a packet
  ahead of a strict KEXINIT, a refused host key and a forged signature.
  **OpenSSH takes no rekey before a user is signed in**, from either side
  (it answers KEXINIT as an unknown message), so the rekey against it is
  S4's.
- **S3. The keyring's `ssh` door**: the host key made and kept, signing,
  the keys let in. **Built on 30 November**, with S4 (`sshkeyproto.h`,
  `keyring.c`'s `answer_ssh`): HOST, SIGN of 32 bytes, ALLOWED for a key
  and a user name (decision 8, checked here for keys as `login`'s CHECK
  checks it for a password), LIST, ADD and REMOVE. The seed is
  `/Keyring/ssh-host-key` and the keys `/Keyring/ssh-keys`, both beside
  the seal (decision 4). This said `x86-lock-keyring`'s shape; it is held
  by `x86-sshd` instead, through real sign-ins, since every op is one a
  sign-in or `ssh-keys` makes.
- **S4. `sshd`, a shell and a command**: user authentication by password
  and by key, `remoteshell.lua` out of `telnetd`. **Built on 30
  November.** The kit's connection layer is `ssh_conn.c` (RFC 4252 and
  4254: `password`, `publickey`, `session` channels, windows), held in
  `tools/test_ssh.c` in memory and against OpenSSH both ways - a key and a
  password, a command's output, stderr and exit status, 64 MB through the
  window with rekeys from each side, and against OpenSSH 16 MB and 4 MB
  with its own rekeys every megabyte. Its Lua door, `ssh_kosmos.c`, calls
  the Network Kit connection's `read` and `write` itself, as the TLS Kit
  does, so a program sees channel text and events and never the
  connection's bytes. `sshd.lua` is telnetd's loop on it, with a line
  discipline for a terminal; `ssh-keys` lists, adds and removes keys;
  `opt/kosmos/sshd=22` starts it at boot. **A machine with no password**
  lets in only a key somebody added - the decisions did not say, and that
  is the reading that lets nobody in by default. The suite `x86-sshd`
  drives it with the Mac's `/usr/bin/ssh`: the host key, a key, a command
  and its exit status, stdin, a terminal with Backspace and Control-C, the
  password right and wrong, the wait after three wrong while a key still
  signs in, and a key removed.
- **S5. SFTP**: the Mac's `scp` and `sftp` both ways, a file with every
  byte value, a folder with `-r`, through regions. In `x86-sshd`. **Built
  on 1 December.** The packets are `user/kits/ssh/sftp.c` (`sftp.h`),
  framing and replies only, so the client in S8 has them too; the binding
  takes the `sftp` subsystem once `sshd` has given the connection a region,
  and hands each request up as an event. A READ lands in the region's
  first 256 KB by `fs.read_into` and goes out from there; a WRITE's data
  is laid down after it by the kit, one after another through a pump, and
  written out with `fs.write_from_at` - so a file's bytes are never a Lua
  string. Paths not absolute are from `/Home`; times and permissions sent
  by `scp -p` are agreed with and not kept. **The channel ends with exit
  status 0 when the client sends EOF**, as OpenSSH's `sftp-server` does:
  without the status `scp` reported failure after every byte had arrived.
- **S6. The Servers window and the Lock page**: the Command line row for
  SSH, the fingerprint and the keys let in on the Lock page. **Built on 1
  December.** The Servers window has a second Command line, *SSH*, on the
  Telnet page's shape: Running, the port, how a connection signs in, Start
  with the machine (which the shell honours at boot, as it does Telnet's,
  unless the boot word started `sshd` already), the host key's
  fingerprint, and the sessions with a Disconnect each. Preferences' Lock
  page has a card, *Over the network*: this machine's key, each key let in
  with a Remove, and a field a key's line is pasted into, named by its
  comment. Preferences holds no door; the window manager, which holds the
  keyring's `ssh` door already, answers it (`ssh_state`, `ssh_allow`,
  `ssh_forbid`). In `x86-lockpage` and `x86-servers`.
- **S7. A terminal in the Terminal**: the VT Kit, held to sessions of
  `vi`, `top` and `less` recorded from an xterm, in `tools/test_vt.c`; the
  Terminal's grid; `CON_OP_SIZE` and its pulse. A suite runs a program that
  writes escape sequences in the Terminal and compares the screen. **Built on 1 December.** The VT Kit is `user/kits/vt/` - Paul
  Williams' DEC parser into two grids of cells, written in a lane - held
  by `tools/test_vt.c` to `vi`, `less` and `top` recorded under
  `TERM=xterm-256color` (`tools/vt/`), whole and a byte at a time, and to
  five megabytes of noise; `vt_kosmos.c` gives Lua a terminal and a row's
  *runs*, cells of one look each, so the Terminal draws a run with a fill
  and a text call. The console protocol has `CON_OP_SIZE`, and
  `CON_OP_GRID`, which a program sends to have the Terminal draw it as a
  grid until it asks for lines again or ends. **The pulse became RAW
  coming back**: a program on a console waits in RAW, so a resize answers
  that RAW at once with no keys, `resized` set and the new size, and RAW
  takes a time limit in `ticks`, so `ssh` can wait on keys and the
  network both - a pulse would have needed a second endpoint and a way to
  wait on two, which a Lua program here does not have. The machine's own
  console is lines and answers both with `CON_ERR_BAD_OP`. The suite is
  `x86-vt`: a probe asks for a grid, writes escape sequences, asks where
  the cursor is, reads a key and the Up arrow, and the rows the Terminal
  showed are compared, with the red of a background looked for on the
  screen.
- **S8. `ssh`, the client - built in 0.12.175** (`testing.md` 18.1081):
  `ssh [-p port] user@host [command]`, `user/bin/programs/ssh.lua`, on the
  SSH Kit's client side (`ssh.client`, `s:password`, `s:open`,
  `s:resize`). In the Terminal it asks for a grid and the server for a
  pseudo-terminal named `xterm-256color` of the grid's size, passes bytes
  both ways untouched and tells the server when the window is resized; at
  the machine's own prompt, which is lines, it sends a line at a time. The
  server's key is kept in `/Home/Settings/SSH/known_hosts`, one line a
  server, `host:port` and the key in hex: a new one is shown by its
  fingerprint and asked about, a changed one refused with the line to
  take out named. **The password is asked only once the server has proved
  it holds the key kept for it** - the kit says so as `host_known` - so it
  cannot be typed for an impostor; the first version asked before the
  handshake, and the suite's changed-key case found it, waiting for a
  password that should never have been asked. The console's RAW now
  honours its time limit on the machine's own console as well, so `ssh`
  waits on keys and the network both there too. The client declares no
  `needs network`: like `telnet`, it reaches `/Network` through its
  namespace, and declaring it made the Terminal, which holds no card,
  refuse to start it. The suite is `x86-ssh`: the Terminal runs `ssh` to
  the guest's own `sshd` through a port QEMU forwards back. **Left for
  later**: `vi` in a Linux sandbox reached over SSH, and the Mac's own
  sshd with Remote Login on, by hand.
- **S9. SSH's page in the Servers window - built in 0.12.178**
  (`docs/servers-rework.html`, agreed by Diego as drawn on 1 December:
  "go with all as drawn, build it"). The Servers window has a page a
  server, each named with its protocol, and SSH's is its own rather than
  half of *Command line*. On it: **Sign in with** *Key or password* or
  *Key only* (`sshd 22 keys`, refusing every password without asking the
  keyring, and carried at boot by init); **this machine's key** with Copy
  and *Make a new key...* - the keyring's new `SSHKEY_OP_REKEY` writes a
  new seed over the old, and `sshd`, which asks for its host key on every
  connection, offers it from the next; **the keys let in**, each with its
  fingerprint, when it was added and when it last signed somebody in -
  `SSHKEY_OP_USED`, which the kit sends once a key's signature has been
  checked and never for a key merely offered, and the list kept in a
  second shape, `KSSHKEY2`, with the first read as it was; *Add a key...*
  from a pasted line or a `.pub` file chosen in the Open window; and
  *Make a key for another machine...*, a pair made by the SSH Kit in the
  window's own process (`ssh.keypair`) and written as OpenSSH writes one
  (`ssh_private_file`, `ssh_public_line`, held to `ssh-keygen` by
  `test_ssh`): its public half let in at once, its private half saved to
  `/Home/Keys/<name>` and kept by nothing else. The sessions say who
  signed in, how, since when, and whether it is a terminal, a command or
  files. Preferences' Lock page keeps a line, *SSH keys*, with *Open
  Servers*, which opens the window on this page. In `x86-lockpage` (its
  step 5: a key added and removed, one made that OpenSSH's `ssh-keygen`
  reads and `ssh` signs in with, its date, and a new host key that
  `ssh-keyscan` is shown) and `x86-servers`.
