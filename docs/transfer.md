<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Transfer: files to and from other computers by SFTP and FTP

Diego, 2 December 2026: "create ftp/scp client for kosmos to transfer files
from and to other systems". Written the same day, before any of it is
built, as `CLAUDE.md` asks of a new application (*An app is designed before
it is written*), and **agreed the same day** with every decision as
recommended:

- **what a person can do** with it, below;
- **the mockup**, `docs/transfer.html`;
- **the architecture**, the rest of this page;
- **the diagram**, `docs/transfer-architecture.png`, drawn from
  `docs/transfer-architecture.html`.

The decisions at the end are Diego's. Nothing here is agreed yet.

**In short.** Another computer's files become a place under `/Network`, the
way an SMB share already is: `/Network/m700` over SFTP, `/Network/mirror`
over FTP. Tracker, the Open and Save window, `cp` and every program reach
them with nothing new in any of them. On top of that sits **Transfer**, a
small window with this computer on the left and the server on the right,
and a list of copies underneath that shows each one's progress, can be
paused, and picks up where it stopped. Underneath, the SSH Kit learns the
client half of SFTP, a new FTP Kit speaks FTP and FTPS, and the server that
answers `/Network` for SMB today answers these two as well.

**scp is SFTP.** Since OpenSSH 9 the Mac's `scp` speaks SFTP underneath
(`docs/ssh.md`, feature 3), and every SSH server that Kosmos could reach
offers it. So "an scp client" is an SFTP client, and that is what this
builds. The old scp protocol (`rcp` run over an SSH command) is left out;
decision 9 says why.

## The name

**Transfer.** It is the word a person uses for what it does, it fits the
Internet section beside JetSki, Mail and Maps (`docs/apps-review.md`, the
new scheme), and it names no protocol, so it does not need renaming when a
third protocol joins. The alternatives were *File Transfer*, which says the
same with a word more, and *Remote Files*, which describes the place better
than the window. Diego decides (decision 1).

---

## Feature set

What a person can do with it:

1. **Connect to a server by SFTP, FTPS or FTP**: an address typed as a
   person types it - `sftp://diego@m700`, `m700`, `ftp://mirror.example.org`,
   `ftps://files.example.com:990` - or chosen from the servers saved before.
   The server answers before a password is asked for, so a wrong address is
   said at once, as Connect to Server does for SMB today.
2. **See the server's files as a folder** at `/Network/<server>`: in
   Tracker's Network group, in the Open and Save window, at the prompt with
   `ls` and `cd`. A file there opens in any application that opens files.
3. **Copy both ways** in the Transfer window: drag between the two sides,
   or select and press **Upload** or **Download**. Files and whole folders.
   Tracker's own drag into or out of `/Network/<server>` does the same copy.
4. **Watch the copies**: one row each in the list at the bottom, with its
   size, a bar, the speed, the time left, and Pause and Stop. Several
   queued; they run one after another. The window can be closed and the
   copies go on; opened again, it shows them.
5. **Pick up an interrupted copy where it stopped.** A copy is written
   under a `.part` name and renamed when whole. If the network drops, the
   server goes away or Kosmos restarts, the row says so and **Resume**
   continues from the bytes already there.
6. **Be asked before anything is replaced**: when a file of that name is
   already there, a sheet shows both, with their sizes and dates, and
   offers Replace, Keep Both and Skip, and "Do the same for the other 11".
7. **Know it is the same server.** SFTP: the server's key is shown by its
   fingerprint the first time and remembered in
   `/Home/Settings/SSH/known_hosts`, the file `ssh` already keeps. A key
   that has changed is refused, and the window says which line to remove.
   FTPS: the certificate is checked the same way.
8. **Sign in with a key or a password.** This computer has a key of its own
   for signing in elsewhere, made once, kept in the keyring, and its public
   line shown with **Copy** to paste into the other machine's
   `authorized_keys`. A password can be remembered in the keyring, as an
   SMB share's is.
9. **Manage files on the server**: New Folder, Rename, Move to Trash
   (which on a server deletes, and says so first), Get Info.
10. **Save servers** with a name of their own ("M700", "Web host"): the
    address, the protocol, the user, how to sign in, and the folder to open
    on each side. Never a password outside the keyring.
11. **Use plain FTP where nothing else is offered**, said plainly: the
    status line says *Not encrypted* in the warning colour, and a password
    for it is never remembered (decision 5).
12. **At the prompt**: `cp`, `ls`, `mv` and `rm` on `/Network/<server>`
    paths; and `scp`, a short program for the habit and for scripts, that
    connects and copies in one line (decision 9).

What it does not do, in this design: the old scp protocol, active-mode
FTP, FTP over a proxy, editing a file on the server in place while it
stays open in an editor (it is copied, edited and saved back like any
`/Network` file), and synchronising two folders. Sync would be a later
step on the same copy job.

---

## Architecture

### At a glance

Each piece and what supplies it. *Kept* is used as it is; *grows* gains
something; *new* is written for this.

| Piece | What supplies it | |
|---|---|---|
| The Transfer window: two sides, the copy list, the questions | **`user/bin/apps/transfer.lua`**, Lua, on the UI kit | new |
| Both sides' listings, asked without the window waiting | `window:ask` (`docs/nowait.md`, N3) | kept, once built |
| The server's files as a folder for every program | **the `/Network` file server** - `smbfs` today (`user/servers/smbfs.c`), speaking `diskproto.h` | grows |
| Connecting, a server's state, its key | `shareproto.h`: PROBE, CONNECT, STATUS | grows |
| SFTP's packets, both halves | the SSH Kit: the server's `sftp.c` (`sftp.h`), the client's `sftp_client.c` (0.12.205) | built |
| SSH itself: key exchange, cipher, sign-in, channels | the SSH Kit, `ssh.c` and `ssh_conn.c` | grows: the client's `subsystem` request |
| FTP and FTPS | **the FTP Kit**, `user/kits/ftp/`, C | new |
| TLS for FTPS | the TLS Kit's core, `user/kits/tls/tls_core.h` | kept |
| TCP | the Network Kit's C client, `netclient.h` | kept |
| Copies, queued, with progress, resume and overwrite answers | **the copy job**: `cp --job`, `user/bin/programs/cp.lua`, on `files.copy` | grows (designed in `sharing.md`, not built) |
| A file's bytes between two places, through a region | `files.copy`, `regions.lua`, `fs.read_into`, `fs.write_from_at` | kept |
| Known hosts | **`knownhosts.lua`**, moved out of `ssh.lua` | new, from `ssh` |
| Remembered passwords, this computer's key, the signing | the keyring, `user/servers/keyring.c` | grows: two kinds |
| An address as typed, the saved servers | `user/lib/netshares.lua` | grows: `sftp://`, `ftp://`, `ftps://` |
| Tracker's Network group, Connect to Server | `tracker.lua`, `connect.lua` | grows: the protocol shown |
| `scp` at the prompt | **`user/bin/programs/scp.lua`** | new (decision 9) |

### What exists today, checked against the code

- **The SSH Kit has SFTP's server half only.** `sftp.c` parses requests
  (`sftp_take`) and builds replies (`sftp_status`, `sftp_handle`,
  `sftp_data`, `sftp_attrs_reply`, `sftp_name_*`). There is nothing that
  builds a request or parses a reply. `docs/ssh.md` S5 says the packets
  were put in the kit "so the client in S8 has them too"; S8 built `ssh`,
  which has no SFTP.
- **The kit's client side opens only a shell or a command.**
  `ssh_conn_open` sends `exec` or `shell` (`ssh_conn.c` lines 557 and 560);
  `subsystem` is accepted on the server side only (line 612).
- **The kit's C client can sign in with a key** (`ssh_conn_auth_key`,
  Ed25519, used by `tools/test_ssh.c`), but its Lua door offers only
  `s:password`, and `ssh.lua` signs in by password alone.
- **`smbfs` serves `/Network` read only.** Every write, delete, rename and
  new folder is refused with "is open read only" (`smbfs.c` around line
  3759); read-write is `sharing.md`'s N10, not built. *Since T4 an SFTP
  server is written to; an SMB share still is not (below, T3 to T5 as
  built).*
- **`cp` has no `--job` mode** and `files.copy` refuses a folder ("copying
  a directory is not done yet"). Both are designed in `sharing.md` (*The
  busiest paths*) and not built.
- **There is no `scp` or `sftp` program on Kosmos.** The Mac's `scp` and
  `sftp` reach Kosmos's `sshd`; nothing on Kosmos reaches out.
- **Nothing speaks FTP.**

### A remote server is a place under `/Network`

**This is the decision the rest stands on** (decision 2). `sharing.md` made
an SMB share a disk: a C server that speaks `diskproto.h` - a folder's
names a page at a time, a file's facts, a read into the caller's region, a
write from it - mounted at `/Network`, so that every program reaches a
share through the namespace with no client code of its own. An SFTP or FTP
server is the same shape. So:

- **Another application wants this.** Every one that opens or saves a
  file: Text Editor opening a page on a web host, Music playing from the
  Mac, Write saving to a server, the Open and Save window browsing one. A
  client living inside the Transfer window would give them nothing.
- **Something already supplies most of it.** `smbfs` already has what a
  remote filesystem needs apart from the protocol: a reply held while the
  server answers and the caller never stuck behind it, listings kept and
  answered from memory when fresh, *gone away* when a server stops
  answering, a waiter thread per connection on the stack's ring, the
  keyring's door, and `shareproto.h`'s PROBE, CONNECT and STATUS that
  Connect to Server and Tracker already speak. 4,330 lines, most of them
  about holding and caching rather than about SMB.

So **the `/Network` file server grows two protocols** beside SMB. A second
server copying `smbfs`'s skeleton would be the copy the premise calls a
defect. The step that begins it (T3) first separates `smbfs.c`'s
protocol-independent half from its libsmb2 half and measures what that
costs. How cleanly it separates is **not checked**: libsmb2 has its own
event loop, which the server services, and SFTP and FTP will be stepped
from the same loop through their kits' sans-I/O interfaces. Renaming
`smbfs` to `netfs` once it answers three protocols is decision 3.

**What `/Network/<server>` holds for each.** An SMB server has shares, so
its folder lists them. An SFTP or FTP server has one tree, so its folder
*is* that tree from `/`, and Transfer and Tracker open it at the folder the
server calls home (SFTP's `REALPATH "."`, FTP's `PWD` after sign-in). A
server is named as it was typed, or by its saved name; one reached by two
protocols at once is told apart by the protocol after its name
(`m700 (SFTP)`), as two SMB servers of one name are told apart by address.

**Reads and writes go through `diskproto.h` unchanged** where it already
has the operation: `LIST`, `GETATTR`, `READ` into the caller's region,
`WRITE_AT` from it (`docs/diskfs.md`), `DELETE`, `RENAME`, `MKDIR`,
`SETATTR` for a date. `disk_node.dated` is set, so Tracker's Modified
column reads the server's dates as it does a share's.

**What `shareproto.h` gains:**

- **PROBE answers what the server proved.** For SFTP, the host key's
  algorithm and its 32 bytes, after the key exchange and before any
  password; for FTPS, the certificate's SHA-256. PROBE already answers
  before a password is asked for, and this is the same moment.
- **CONNECT carries the key the person accepted**, and the server refuses
  the connection if what it is shown is different. The file server never
  reads `known_hosts`: it holds no `/Home` (`sharing.md`: it is handed its
  endpoint, the stack and the console). The window checks the key against
  the file, through `knownhosts.lua`, and tells the server which key to
  expect. The SSH Kit's client already takes an expected key
  (`ssh.client(conn, known)`), so the check itself is the kit's.
- **A protocol field** in `share_server`, so STATUS says SFTP, FTPS or
  FTP, and whether the connection is encrypted.

### SFTP, in the SSH Kit

The kit gains the client half of what it has, and nothing else:

- **`subsystem sftp` from the client** (`ssh_conn.c`): one more channel
  request beside `exec` and `shell`.
- **SFTP's requests built and replies parsed** (`sftp.c`): `INIT`, `OPEN`,
  `READ`, `WRITE`, `CLOSE`, `OPENDIR`, `READDIR`, `STAT`, `LSTAT`,
  `SETSTAT`, `REMOVE`, `MKDIR`, `RMDIR`, `RENAME`, `REALPATH`; the reply's
  `DATA` pointed at where it lies in the packet, as a server-side `WRITE`'s
  data is today, so the file server copies it once, into the caller's
  region.
- **`limits@openssh.com`**, when the server offers it, for the largest
  read and write it takes; 32 KB when it does not, which every SFTP server
  takes. That OpenSSH's server offers it in the version on the Mac is
  **not checked**.

Held where the rest of the kit is held: `tools/test_ssh.c`, against the
Mac's own `sftp-server` run as this user, both ways, a file with every
byte value, a folder, a rename, a refusal.

**Signing in with a key.** The C client has it; it needs a key to sign
with. **This computer's key** (decision 6) is an Ed25519 key made once and
kept in the keyring as a new kind, `KEY_KIND_SSH_ID`, and it never leaves
the keyring: the file server asks it to sign, the way `sshd` asks for the
host key's signature through the `ssh` door. Its public line is what
Transfer's Connect sheet shows with **Copy**. `ssh` at the prompt uses the
same key, through the same door, when it is given one.

### FTP and FTPS, in a new FTP Kit

**Another application wants it**, though fewer than want SFTP: the file
server first; JetSki, for an `ftp://` link a page offers; Packages or
Automations, for a mirror that offers files by FTP. And **nothing supplies
it today**. So it is a kit, `user/kits/ftp/`, in C, with one door, written
as the SSH Kit is: **sans-I/O**, handed the bytes that arrived and
answering the bytes to send, so it is held to recorded conversations on the
Mac and run in the file server's loop without a thread of its own.

- **The control connection** (RFC 959): commands and the three-digit
  replies, multi-line replies included. `USER`, `PASS`, `TYPE I`, `PWD`,
  `CWD`, `SIZE` and `MDTM` (RFC 3659), `MLSD` and `MLST` for listings
  with facts, and `LIST` read as `ls -l` only where a server has no
  `MLSD`; `RETR`, `STOR`, `REST` for resuming, `DELE`, `RNFR` and `RNTO`,
  `MKD`, `RMD`, `QUIT`.
- **Passive mode only**: `EPSV` (RFC 2428), and `PASV` where a server has
  no `EPSV`. Each transfer is a second connection Kosmos opens. Active
  mode would need the server to connect in, past whatever router is in
  between, and is left out.
- **FTPS**: explicit, `AUTH TLS` on port 21 (RFC 4217), and implicit on
  port 990, which some hosts still use; `PBSZ 0` and `PROT P` so the data
  connections are encrypted too, each a TLS session resumed from the
  control connection's, which most servers insist on. TLS is the TLS
  Kit's core over the Network Kit's C client, as `download.c` does for
  HTTPS: one TLS, no second copy.
- **A read at an offset** is `REST n` and `RETR`, which is a new data
  connection. FTP has no other way. So the file server keeps one `RETR`
  open for a file being read straight through and asks again only when a
  read is not where the last one ended, which a copy never does.

**What plain FTP may do** (decision 5). It sends the password and every
byte in the clear. It is allowed, because some servers offer nothing else
and anonymous public mirrors are a real use, and it is said:

- the address `ftp://` tries `AUTH TLS` first, and falls back to plain
  only if the server refuses it, saying so in the Connect sheet before the
  password is typed;
- the status line and the trail show *Not encrypted* in the warning
  colour the whole time;
- **a password for a plain FTP server is never remembered** in the
  keyring, and Remember is not offered for one;
- anonymous sign-in (`anonymous` and no password) needs no warning sheet.

### The copy job

**Another application wants it, and already asks for it.** `sharing.md`
designed `cp --job` for Tracker's copy of a large file into `/Home` (its
busiest path, step 1), and Tracker runs `zip` and `unzip` the same way
today (`start_job`, a `.state` file it watches, a `.stop` file to end
it). Transfer's list is that job, with what Transfer needs and Tracker will
want as soon as it has it:

- **A list of copies**, run one after another in one process of its own,
  started by whoever asks: Transfer, Tracker or `scp`. The window that
  started it can close; the job goes on.
- **Folders**: made on the other side, then each file in them, which is
  what `files.copy` refuses today.
- **`.part` and resume**: each file written as `name.part`, renamed when
  whole. A job started again on the same list finds the `.part`, takes its
  size, and goes on from there with `fs.read_into` and `fs.write_from_at`
  at that offset. Whether the bytes already there are right is checked by
  comparing the last 64 KB of the `.part` with the source before going on
  (decision 7).
- **Overwrite answers**: a name that is already there sets that file
  aside and asks, through the state file, which the window turns into the
  sheet; the job goes on with the next file meanwhile. The answer, and "the
  same for the rest", go back the same way. Nothing is replaced without an
  answer.
- **The state** a window reads on its own clock: files done of files, bytes
  done of bytes, the current file, the rate over the last few seconds, and
  for each file done, failed or waiting, why.

`files.copy` stays the one function that moves a file's bytes, and the job
calls it, through a region, a megabyte at a time.

### The Transfer window

**The thinnest layer there is.** Two sides, each a list of a folder's
files, which is the list Tracker draws (`files.entries`, `files.icon`);
a toolbar; the copy list, which draws a job's state. Every listing is asked
through `window:ask` (`docs/nowait.md`), so a server that stops answering
leaves the window drawing and taking clicks, with "Opening…" where the
rows will be. Nothing in a paint or a click waits on the network.

Its own parts are the layout and the saved servers, kept with the settings
kit under `/Home/Preferences/transfer`, as Connect to Server keeps its
recent ones under `sharing`. It holds no keyring door and no network
capability: everything it reaches is a path, and the file server is who
connects.

### What crosses in a region, and what in a message

- **A file's bytes, always in a region.** From the TCP ring (a region
  shared with the stack) into the file server, decrypted in place, copied
  once into the caller's region; from the caller's region to `diskfs`.
  Never a Lua string, never a message payload (`CLAUDE.md`, *Control by
  message, data by shared memory*).
- **In messages**: `diskproto.h`'s requests and replies, which say where
  and how much; `shareproto.h`'s PROBE, CONNECT and STATUS; a folder's
  names a page at a time; the keyring's sign request of 32 bytes and its
  64-byte signature.
- **Between the job and a window**: its state file, read a few times a
  second, as Tracker reads `zip`'s.

### What is C and what is Lua

- **C**: the file server and every byte it moves; the SSH Kit's SFTP
  client half; the FTP Kit; TLS; the keyring's new kinds. All of it runs on
  behalf of another process, which is the layer rule.
- **Lua**: Transfer, the copy job's loop over a list (one call a megabyte),
  `knownhosts.lua`, `netshares.lua`, `scp`, Connect to Server.

### The busiest path: a large file both ways

**Downloading 1 GB from the Mac by SFTP**, `/Network/mac/Movies/film.mkv`
to `/Home/Videos`:

1. The copy job calls `fs.read_into` on the `/Network` path for a megabyte
   into its region: one message to the file server, the region's
   capability with it. **Lua: one call a megabyte.**
2. The file server has several SFTP `READ`s in flight for that megabyte,
   each as large as the server takes, so a round trip is paid once for a
   whole window of reads.
3. Each reply arrives in the TCP ring, a region the stack shares. The SSH
   Kit checks Poly1305, decrypts in place with ChaCha20, counts the
   channel window, and points at the `DATA`. **The one copy**: from there
   into the caller's region at its offset.
4. The job calls `fs.write_from_at` on `/Home`: `diskfs` writes from the
   same region.

**Uploading** is the same in reverse: `fs.read_into` from `/Home`,
`fs.write_from_at` on the `/Network` path; the file server lays the
region's bytes into SFTP `WRITE`s, several in flight, encrypted in the out
ring.

**Where the time goes**, in the order expected: ChaCha20-Poly1305, which
is the Crypto Kit's vector code put there for WireGuard; the network
itself, which since TCP's step B has window scaling and a ring as large as
a connection asks (`testing.md` 18.741); the disk; and the one copy into
the region. Lua's share is one call a megabyte. **Measured when it is
built**, on the M700 against the Mac, beside the Mac's own `scp` to Kosmos's
`sshd` and beside SMB's read of the same file, and the three numbers
written in `testing.md`.

**FTPS** is the same path with a TLS record where the SSH packet was;
plain FTP has no cryptography and its time is the network and the disk.

### How it is tested

- **On the Mac, without a boot**: the SSH Kit's SFTP client against the
  Mac's `sftp-server` in `tools/test_ssh.c`; the FTP Kit against recorded
  conversations and against a local FTP server run as this user, in a new
  `tools/test_ftp.c`; `netshares.lua` and `knownhosts.lua` in their Lua
  host tests.
- **In a guest suite**: the guest reaches a server on the Mac through
  QEMU's port forward - `sshd` from Homebrew's OpenSSH or the Mac's own
  run on a port of its own, as `test_ssh.c` already runs it, and an FTP
  server run the same way. `/Network/<server>` listed, a file of every
  byte value both ways, a folder, a `.part` resumed after the connection
  is cut, an overwrite answered, a changed host key refused.
- **The window**: a display suite that opens Transfer, copies, and checks
  that it never stops drawing while the server is made to stop answering
  (`nowait.md` N1's two lines fail it).

Which FTP server to run on the Mac is **not chosen**; Python's `pyftpdlib`
is one, and it is a download (decision 8).

### The order to build it in

Each leaves a permanent test, and its suites pass before the next.

- **T1. SFTP's client half in the SSH Kit**: the subsystem request,
  requests built, replies parsed, `limits@openssh.com`. Held against the
  Mac's `sftp-server` in `test_ssh.c`.
- **T2. This computer's key**: `KEY_KIND_SSH_ID` in the keyring, made
  once, signing through a door the file server holds; `ssh` at the prompt
  uses it too; `knownhosts.lua` out of `ssh.lua`.
- **T3. SFTP under `/Network`, reading**: `smbfs.c` separated into the
  part about holding and caching and the part about SMB, and SFTP added
  beside SMB; PROBE with the host key, CONNECT with the expected one;
  `netshares.split` takes `sftp://`; Connect to Server and Tracker show the
  protocol. Every program can then read from an SFTP server.
- **T4. Writing under `/Network`**: `WRITE_AT`, `DELETE`, `RENAME`,
  `MKDIR`, `SETATTR` for SFTP - and for SMB, which is `sharing.md`'s N10,
  through the same operations (decision 4).
- **T5. The copy job**: `cp --job` with a list, folders, `.part` and
  resume, overwrite answers. Tracker's large copies use it.

**T3 to T5, as built** (2 December 2026, in a lane; folded in by the main
session):

- **The protocol half is `user/servers/sftpfs.c`** (`sftpfs.h`): one SFTP
  connection - the SSH Kit's transport and sign-in, the `sftp` subsystem,
  `sftp_client.h` as it is - turned into a disk's operations, sans-wait,
  answering through a hook from inside `sftpfs_pump`. Held by
  `tools/test_netfs.c`, 38 checks, against `tools/test_netfs_peer.c`: the
  kit's own server half signing one account in by its password, with the
  Mac's `/usr/libexec/sftp-server` behind `subsystem sftp`, and a
  `--cut-after` that drops each connection without a word. The Mac's
  `sshd` was not used: it signs a password in through PAM and this user's
  real password.
- **`smbfs.c` answers `sftp://` addresses** through that half: a server
  record, the waiter, callers held and swept, folders kept, handles closed
  when idle, away and tried again are shared, and the seam is one section
  that says which record each answer belongs to. **How far it separated**:
  the SFTP half is a file of its own; the SMB half is still libsmb2 code
  inside `smbfs.c`, reached through `live()` and a protocol switch at each
  place the two differ (settle, close, a folder's listing, an open, a read,
  an ECHO). Moving SMB's half out the same way is the next piece of T3's
  separation, and renaming the server `netfs` is decision 3.
- **`/Network/<server>` for SFTP is the server's tree from `/`**, named as
  typed, `m700 (SFTP)` beside an SMB server of the same name. PROBE proves
  the key and asks nothing; CONNECT takes the expected key in
  `share_ask.host_key` (zeros: none) and refuses another as "is not the
  server it was"; KEY (`SHARE_OP_KEY`) says the key proved, its
  fingerprint and the folder the server calls home.
- **Writing (T4), for SFTP**: WRITE, WRITE_AT (with DISK_CREATE and
  DISK_CUT, so `fs.size` too), DELETE (a folder's by RMDIR), RENAME (a name
  or a path on the same server, replacing by `posix-rename` where offered)
  and MKDIR, each caller held until the server answers, a write's bytes
  sent from the caller's region. SETATTR is refused in words - a date by
  FSETSTAT is still to add. **SMB stays read only** (N10), with WRITE_AT
  now refused in the same words as the rest.
- **`cp --job`** (`user/bin/programs/cp.lua`): the list, folders made then
  their files, each through `name.part` renamed when whole, a `.part`
  resumed when its last 64 KB agree with the source, a name already there
  asked about through `FILE.state` and answered through `FILE.answers` while
  the job goes on, `FILE.stop` between pieces. The loop over a file belongs
  in `files.copy`, given an offset, and moves there when `files.lua` is
  next opened.
- **The guest suite is `tools/run_transfer.py`**: probe, a wrong password,
  `/Network` listed, every byte value read and written, a folder, a rename,
  a delete, the copy job down with a name asked about and up, and a copy
  cut in its second megabyte resumed from its `.part`.
- **Not yet**: the keyring and this computer's key for SFTP (T2) - a
  password is given every time; `init.lua`'s `share_connect` carrying the
  expected key and a door to KEY; `netshares` and the windows taking
  `sftp://`; SETATTR; free space (`statvfs@openssh.com`); SMB's writes
  (N10).
- **T6. Transfer**, the window, on `window:ask` (`nowait.md` N3 first).
  The dated screenshot gains it (`CLAUDE.md`, *A new application joins
  the picture*).
- **T7. The FTP Kit, and FTP and FTPS under `/Network`.**
- **T8. `scp`** at the prompt (decision 9). **Built in 0.12.216**
  (`user/bin/programs/scp.lua`): `scp [-P port] from to`, one side
  `user@host:path`. The file server connects as it does for Transfer, the
  key checked against `known_hosts` as `ssh` checks it, the password read
  with no echo (`askline.lua`, shared with `ssh`); then `cp --job` copies,
  folders and `.part` included, and the server is let go of after unless
  it was connected before. A path there without a `/` is from the
  server's home. `x86-ssh` copies a file up to the guest's own `sshd` and
  down again, byte for byte. A job cannot write into `/Temporary`, whose
  `ramfs` has no write at an offset (roadmap).

**T6 and T7, as built** (2 December 2026, in a lane; folded in by the main
session):

- **The FTP Kit is `user/kits/ftp/`** (`ftp.h`, `ftp.c`): sans-I/O, as the
  IRC Kit is - replies read from whatever bytes arrived, multi-line ones
  included; commands built and refused when a name holds a line's end;
  `EPSV`, `PASV` and `PWD` answers read; `MLSD`/`MLST` facts and `ls -l`
  lines, with a date without a year read against today; `MDTM`'s time.
- **The protocol half is `user/servers/ftpfs.c`** (`ftpfs.h`), the same
  shape as `sftpfs` - the same answers, phases, endings and SFTPC_*
  numbers - so `smbfs.c` steps either through one seam. What FTP needs
  that SFTP does not is a second connection: the data connection, opened
  to the control connection's address and never the one a `PASV` answer
  names, at the port `EPSV` (or `PASV`) says. One command at a time, so
  operations queue. `ftp://` asks `AUTH TLS` and goes on in the clear only
  if it is refused, which the probe says; `ftps://` on 990 is TLS from the
  first byte, on any other port `AUTH TLS` or nothing. Once encrypted,
  `PBSZ 0` and `PROT P`, and every data connection is TLS showing the same
  key as the control connection. **The key pinned is the certificate's
  public key, hashed with SHA-256**, checked against the expected one as
  an SSH host key is, whatever the authorities say of the certificate.
  Listings by `MLSD`, `LIST` where a server has none; a file's facts by
  `MLST`, else `SIZE`, `MDTM` and `CWD`. A file read straight through keeps
  one `RETR` open and asks again only when a read is not where the last
  ended; a write at an offset is `REST` and `STOR`, and `APPE` where a
  server refuses `REST` for a store. **Held by `tools/test_ftp.c`**, 192
  checks, against `tools/ftppeer.py` - Python's standard library, since
  `pyftpdlib` is not on this Mac: in the clear, an older server (no MLSD,
  MLST, EPSV, or REST for a store), explicit and implicit FTPS, a wrong key
  refused, `ftps://` to a server with no TLS refused.
- **`smbfs.c` answers `ftp://` and `ftps://`** through the seam SFTP uses,
  now spoken through `r_*` wrappers that pick `sftpfs` or `ftpfs` by the
  server's protocol. Its waiter watches two connections, the second FTP's
  data connection - watched only while something moves on it, since a read
  kept open between reads leaves bytes waiting on purpose
  (`ftpfs_data_wants_in`). A server's name is as typed, `m700 (FTP)` beside
  one of the same name by another protocol. No account is `anonymous`,
  with no password. KEY answers for FTP: "tls" and the certificate's key,
  or "none" for a server in the clear, so a window can say so before the
  password. STATUS's sealing is whether TLS is up.
- **Transfer** (`user/bin/apps/transfer.lua`): the two sides, Upload,
  Download, New Folder, dragging between the sides or from Tracker; the
  copies underneath, each a `cp --job`, run one after another, with Pause,
  Resume, Stop, Remove, Show, Pause All and Clear Done acting on the chosen
  copy; Resume writes the job again with only what is not done. A name
  already there is a sheet - Replace, Keep Both, Skip, and the same for
  the rest - and `cp` learned "both", the next free name beside the one
  there. Connect to Server takes `sftp://`, `ftps://`, `ftp://` or a bare
  name (SFTP), probes first, shows a new key's fingerprint and keeps it in
  `known_hosts` once accepted - a certificate's under `ftps://host:port`,
  so `ssh` never reads it as a host key - refuses a changed key with no
  way round, and says an FTP server without TLS is unencrypted before the
  password goes. Saved servers are `remotehosts.lua`'s hosts, Remote
  Terminal's too, the protocol among their fields (below). **Held by
  `tools/run_transfer.py --window`**; the FTP and FTPS checks under
  `/Network` are in the suite's main part.
- **Not yet**: the copies a window started are not shown again by a
  window opened later; a write to an FTP server is a data connection a
  megabyte, since the copy job writes in pieces; a server that insists a
  data connection resumes the control connection's TLS session (vsftpd's
  `require_ssl_reuse`) refuses this one's, which starts each anew;
  `netshares` (Tracker's Network group) does not list an FTP or SFTP
  server; its own icon. The per-row buttons, `ftp://` in Connect to Server
  and the protocol field are built (below).

**T6 and T7, the rest, as built** (3 December 2026, in a lane; for the
main session to fold in):

- **A copy's buttons are on its row**, as `docs/transfer.html` draws them:
  Pause and Stop while it runs, Stop while it waits, Resume (filled) and
  Remove once it stopped, paused or failed, Show once it is done. The row
  draws them with the kit's own button and keeps where each was drawn, so
  a press on one is held and the release acts over the same button; a
  press anywhere else on the row is the list's. Each is published by its
  words and the copy's name, `button/Stop row.bin`, its press the function
  the click runs. The foot row of buttons that acted on the chosen copy is
  gone; the list has its room.
- **The protocol is a host's field**: `protocol` in each file under
  `/Home/Settings/Hosts`, "sftp", "ftps" or "ftp", checked by
  `remotehosts.clean` as every field is, and a file written before it
  existed reads as "sftp", with the protocol's own port when the file has
  none. Transfer writes it with the host and reads it back; Remote
  Terminal's host sheet writes back what it read, so an FTP server edited
  there stays one. `/Home/Preferences/transfer`'s `protocols` table is no
  longer read: a host Transfer saved as FTP before the field reads as SFTP
  until it is connected and saved again.
- **One reading of an address for both windows**: `remotehosts.parse_url`
  (an address with `sftp://`, `ftps://`, `ftp://` or nothing in front),
  `remotehosts.url` (what smbfs is handed), `remotehosts.key_name` (what a
  key is kept under in `known_hosts`, a certificate's with `ftps://` in
  front), `remotehosts.key_fingerprint` and `remotehosts.label` (its place
  under `/Network`, a name told apart by its protocol or address looked
  for before the bare one). They were Transfer's own; Connect to Server
  uses them too, so the two cannot disagree. The architecture table names
  `netshares.lua` for an address as typed, and `netshares.split` still
  reads SMB and `sftp://` for Tracker; folding the two into one is left.
- **Connect to Server takes `sftp://`, `ftps://` and `ftp://`**
  (`connect.lua`): PROBE, then KEY, on the window's clock; a key new to
  this computer said by its fingerprint and kept in `known_hosts` as the
  sign-in goes, on Connect; a changed key refused with no way round; an
  FTP server that refused TLS said, in the warning colour, to carry the
  password and the files as they are, before the password is typed;
  Remember hidden, since no password is kept for these yet. Signed in, the
  server's place under `/Network` opens in a Tracker window, since the
  Network group does not list it yet. An address with nothing in front is
  SMB, as before. Its fields are published by name: Address, Name,
  Password.
- **A Lua door to the FTP Kit is not built, because nothing asks for
  one.** Every FTP operation a window or program wants goes through
  `/Network`, which `smbfs.c` serves with `ftpfs.c` on the Kit (decision
  2); Transfer, `cp --job` and Connect to Server speak paths and
  `fs.share_*`. A door would be a second way to the same server, which
  the premise counts as a defect, until an application needs something
  `/Network` cannot say.
- **Held by `tools/run_transfer.py --window`**, which now also checks the
  saved host's file for `protocol = "ftp"`; a copy held by Pause All whose
  row offers Stop alone, stopped by it, then offering Resume and Remove,
  resumed by them to the Mac whole, then offering Show; and Connect to
  Server opened with an `ftps://` address - the key said new, Connect, the
  key in `known_hosts` as `ftps://10.0.2.2:<port>`, signed in, its place
  opened in Tracker and listing the server's file - and with an `ftp://`
  one, said not encrypted.

---

## Decisions for Diego

**All ten taken as recommended**, 2 December 2026: "go ahead with your
recommendations". Built after Release 1's Wi-Fi and Bluetooth.

1. **The name.** *Recommended*: **Transfer**, in the Internet section.
   *Alternatively*: File Transfer, or Remote Files.
2. **A server as a place under `/Network`, with Transfer on top.**
   *Recommended*: **yes**, so every application reaches a server's files
   and Transfer is a thin window over paths. *Alternatively*: a two-pane
   window with its own SFTP and FTP inside it, which is quicker to a first
   copy and gives no other application anything.
3. **One file server for `/Network`.** *Recommended*: **`smbfs` grows SFTP
   and FTP** and is renamed `netfs`. *Alternatively*: keep the name
   `smbfs`, or a second server for SFTP and FTP, which would copy most of
   `smbfs`'s 4,330 lines.
4. **Writing to SMB shares (N10) in the same step as SFTP's writing.**
   *Recommended*: **yes**, since both are the same `diskproto.h`
   operations through the same server, and Tracker's drag into a share is
   wanted anyway. *Alternatively*: SFTP and FTP write, SMB stays read only
   until N10 comes on its own.
5. **Plain FTP.** *Recommended*: **allowed, said as not encrypted, TLS
   tried first, and its password never remembered**. *Alternatively*:
   anonymous plain FTP only, or no plain FTP at all.
6. **This computer's key for signing in elsewhere.** *Recommended*: **one
   Ed25519 key, made on first use and kept in the keyring**, which signs
   and never hands it out; its public line shown with Copy. *Alternatively*:
   OpenSSH's way, a private key file in `/Home/Keys`, which any program
   can read.
7. **How a resumed copy checks what is already there.** *Recommended*:
   **the last 64 KB of the `.part` compared with the source** before going
   on, then continue. *Alternatively*: trust the size alone, as most
   clients do; or a whole-file check after, which reads everything twice.
8. **The test peers on the Mac.** *Recommended*: OpenSSH's `sshd` as
   `test_ssh.c` already runs it, and **`pyftpdlib`** for FTP and FTPS - a
   download of about 1 MB (not checked), its size said before fetching.
9. **The old scp protocol, and an `scp` program.** *Recommended*: no old
   protocol, since every SSH server Kosmos meets speaks SFTP; and **yes to
   a short `scp`** at the prompt, `scp file diego@m700:/Home/`, which
   connects through the file server and runs `cp`. *Alternatively*: no
   `scp`, and `cp` with `/Network` paths after Connect to Server.
10. **When.** *Recommended*: **after Release 1's Wi-Fi and Bluetooth**
    (`docs/release1.md`). T1 to T3 are small and would give Release 1
    SFTP in Tracker if Diego wants it there.
