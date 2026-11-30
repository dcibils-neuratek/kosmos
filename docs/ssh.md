# SSH for Kosmos: a server and a client, so Telnet can go

Diego, 30 November 2026: "Can we do ssh client and server so we stop using
Telnet at some point?", and "Yes" to its design first. Written the same
day, **for Diego to agree**; nothing here is built. The diagram is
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
nothing new: its own `ssh`, `scp` and `sftp` talk to `sshd`, and
`tools/kosmos_telnet.py`, with its home-made `get` and `put`, retires.

It is a **modern subset**, not all of SSH: one key exchange, one cipher,
one host key type, a password or a key to sign in, a shell, a command, and
SFTP for files. Every one of those is what OpenSSH on the Mac picks first,
so nothing has to be configured on either side. Most of the cryptography
is already in the Crypto Kit, put there for WireGuard: X25519, ChaCha20
and Poly1305. What is new is **Ed25519** and **SHA-512**.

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
   Line by line, as the Terminal works: a shell and commands, not a
   full-screen editor (*Decisions*, 6).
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
     |    |    |                SHA-256, and new: SHA-512, Ed25519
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

### The Crypto Kit - `user/kits/crypto/`, C, two additions

- **SHA-512** (FIPS 180-4), which Ed25519 hashes with. BearSSL has one, but
  BearSSL is the TLS Kit's and is linked only where TLS is; the Crypto Kit
  is where a primitive any program can use lives, and a SHA-512 written
  beside its SHA-256 is about a hundred lines held to NIST's vectors.
  Whether to take BearSSL's instead is a question for when it is written -
  the premise says the same code twice is a defect, and here it would be
  twice in the tree but never twice in one image.
- **Ed25519** (RFC 8032): sign and verify, on the field arithmetic X25519
  already has. Held to RFC 8032's vectors, in `tools/test_crypto.c` with
  the others.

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
- the machine's **host key**, made on its first start and kept sealed
  like every other secret - it never leaves the keyring: `sshd` asks the
  keyring to *sign* the exchange hash, and is handed the public half
  only;
- the **keys let in**: a list of Ed25519 public keys, each with a name,
  added and removed from Preferences' Lock page or by `ssh-keys add`.

**A sealed keyring cannot sign**, so a machine with a password serves SSH
only once its password has been typed at the keyboard (*Decisions*, 4) -
or at once, if it signs in at boot (D18).

### `ssh` - `user/bin/programs/ssh.lua`, Lua, new

The client: `ssh [-p port] user@host [command]`. A connection through the
Network Kit, the SSH Kit on it, the password asked without echo and
handed to the kit as a `crypto.secret()` - it arrives from the console as
a Lua string, as Telnet's does in `telnetd` (`login.md`, *One place where
Lua does hold the password*), and is dropped - and the server's key checked against
`/Home/Settings/SSH/known_hosts` - asked about the first time, refused if
it changed. In the Terminal, a line typed goes as a line; what comes back
is printed.

### What is C and what is Lua

**C**: everything that is a byte - the SSH Kit, the primitives, SFTP's
packets, the keyring's signing. **Lua**: the two programs, which decide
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
4. **A machine whose keyring is sealed.** *Recommended*: **SSH waits for
   the first unlock** - the host key never leaves the keyring, so a
   machine nobody has signed into at the keyboard does not answer SSH; a
   network boot that must be reachable at once signs in at boot (D18) or
   keeps Telnet for now. *Alternatively*: the host key in a file in
   `/Home/System/SSH`, served from the first second, and readable by any
   program and anyone with the disk - who could then pretend to be this
   machine.
5. **When Telnet goes.** *Recommended*: **after SSH passes every suite
   that uses Telnet today.** `kosmos_telnet.py`'s users move to the Mac's
   `ssh` and `scp` with a key the suite makes; the development stick's
   boot word becomes `opt/kosmos/sshd`; then `telnetd`, its row in the
   Servers window and `kosmos_telnet.py` are removed in one revision.
   *Alternatively*: keep `telnetd` for the suites, off on every machine.
6. **The client's terminal.** *Recommended*: **lines**, as the Terminal
   is: a shell and commands work, `vi` or `top` on the other side do not.
   *Alternatively*: a terminal grid in the Terminal (VT100's escape
   codes), which is a project of its own and other programs - a local
   `top` - would want it too.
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

- **S1. SHA-512 and Ed25519** in the Crypto Kit, held to NIST's and RFC
  8032's vectors in `tools/test_crypto.c`.
- **S2. The SSH Kit's transport**: version exchange, the binary packet
  protocol, `curve25519-sha256`, `chacha20-poly1305@openssh.com`, key
  derivation. A host test replays a conversation recorded from OpenSSH,
  and checks the exchange hash and the keys against values OpenSSH
  printed with `-vvv`'s debugging.
- **S3. The keyring's `ssh` door**: the host key made and kept, signing,
  the keys let in. In `x86-lock-keyring`'s shape.
- **S4. `sshd`, a shell and a command**: user authentication by password
  and by key, `remoteshell.lua` out of `telnetd`. A suite, `x86-sshd`,
  drives it with the Mac's own `/usr/bin/ssh`: a key the suite makes, a
  password through `SSH_ASKPASS`, a command and its exit code, Control-C,
  and a wrong password and its wait.
- **S5. SFTP**: the Mac's `scp` and `sftp` both ways, a file with every
  byte value, a folder with `-r`, through regions. In `x86-sshd`.
- **S6. The Servers window and the Lock page**: the Command line row for
  SSH, the fingerprint and the keys let in on the Lock page.
- **S7. `ssh`, the client**: to `sshd` on the same machine in the suite,
  and to the Mac's own sshd when Remote Login is on there, by hand.
- **S8. Telnet goes** (*Decisions*, 5): the suites moved, the boot word
  changed, `telnetd` and `kosmos_telnet.py` removed.
