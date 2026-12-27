<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos Cloud

Designed and agreed 27 December 2026, every decision as recommended. Nothing here is built, and
nothing is built before Release 1.

The windows are in `cloud.html`, where the buttons work. The diagram is
`cloud-architecture.png`.

Diego, 27 December 2026: "you have a cloud-based hard drive. Your settings
are migrated over accounts, over different computers with the same account.
You can store passwords, you can store encrypted information in the cloud",
and "makes sense to have one Cosmos Cloud account where you can share files,
data, images, pictures, anything between your devices".

**In short.** One account. Whatever a person keeps in it is on every Kosmos
computer they sign in on, and later on their phone. Everything is encrypted
on the computer before it is sent, names included, so the server stores
bytes it cannot read. The server is a program anyone can run. The drive
keeps copies on the computer and works without a network.

---

## What a person can do

**The account**

- Create one in Kosmos Cloud, opened from Preferences: name, email address,
  password, and which server it is kept on.
- Write down a recovery key, print it, or save it to a stick. The window
  asks for one group of it back before it goes on.
- Sign in on another computer with the email address and password, then say
  yes on a device already signed in. Both show the same six digits.
- Sign in with the recovery key when no device is left or the password is
  forgotten.
- Change the password, make a new recovery key, sign out, move to another
  server, delete the account.

**The drive**

- Kosmos Cloud is a place in Tracker's sidebar and in every Open and Save
  panel. Any application opens and saves there without knowing what it is.
- Each file says where it is: *On this computer*, *Only in the cloud*,
  *Being sent*, *Waiting to be sent*, *Two versions*.
- Opening a file that is only in the cloud brings it.
- *Keep on This Computer* and *Remove From This Computer*, for a file or a
  folder.
- Earlier versions and deleted files, for 30 days.
- Two versions of a file, shown side by side: keep one or keep both.

**What else follows the account**, each with a switch on each computer

- Settings, passwords, photos, Mail's accounts, and JetSki's favorites.

**Devices**

- See every device, when it was last seen, and remove one.
- Approve a new one.
- Pass files directly between two devices on the same network.
- One clipboard, and *Carry On* with a document where another device left
  it. Both are off until turned on.

**Other people and applications**

- Share a folder with another account, to look at or to change. Compare six
  words once to be sure of the person. Stop sharing.
- Sign in to an application with Kosmos Cloud. A window of the system's says
  what the application will know, and the person can refuse the email
  address or the folder. It can be ended later.

**Left for later**: a link anyone can open, reading files in a browser on
another system, and shared folders on a phone's lock screen.

---

## How it works, in plain words

Sign in on the study PC and save a letter in Kosmos Cloud. The letter is
written to that PC's disk at once, so Write never waits for a network. A
moment later the PC encrypts it and sends it. The server puts the encrypted
bytes away, notes that something changed, and tells the other devices, which
fetch the new record and decrypt the name. Tracker there shows the letter
as *Only in the cloud* until someone opens it.

The server knows that an account has some number of items, how big each is,
and when each changed. It never learns the names or the contents, since the
keys for those stay on the devices.

If the network is down, the letter says *Waiting to be sent*. If the phone
changed the same letter meanwhile, both are kept and the person chooses.

Two things can open an account: a device already signed in, or the
recovery key. The password only lets somebody *ask* a device. This is stricter than most services, and decision 2 is about it.

---

## The keys

| Key | What it is | Where it is kept |
|---|---|---|
| Account key | 32 random bytes, made on the first device | Each device's keyring. Also on the server, sealed to the recovery key |
| Collection keys | One each for the drive, settings, passwords, photos, Mail's accounts and favorites; 32 random bytes | On the server, sealed under the account key |
| File key | 32 random bytes, new for every version of every file | In the file's record, sealed under the drive's key or its shared folder's |
| Device keys | Ed25519 to sign, X25519 and ML-KEM-768 to receive | The private halves in that device's keyring only |
| Account's sharing key | X25519 and ML-KEM-768 | Public half on the server; private half sealed under the account key |
| Shared folder's key | 32 random bytes | Sealed to each person's sharing key |
| Recovery key | 256 random bits, on paper | With the person. The server has only the public half of a pair made from it |

**Contents.** AES-256 in CCM mode, which the Crypto Kit has
(`crypto_aes_ccm_seal`). Every piece of a file gets a key of its own,
derived from the file key and 32 random bytes stored with the piece, so no
key is ever used for two different texts. The file's number, its version,
the piece's number and whether it is the last are bound to the ciphertext.
A server that swaps pieces, drops the end or serves an old one is caught
when the piece is opened.

**Names.** A file's name, folder, type, size and dates are one small record,
encrypted the same way.

**The password.** Argon2id turns it into an Ed25519 key, and the server
holds the public half. Signing in means signing a number the server just
made. The password never leaves the computer. Somebody who steals the
server's disk can guess at a weak password, and a right guess gets them only
the ability to ask one of the person's devices for a yes.

**The recovery key** is shown as 13 groups of four letters and digits: 256
bits and four more that catch a typing mistake. A key pair is made from it,
and every new account key is sealed to the public half. That is why removing
a device later does not need the paper.

**Sealing to a key pair** uses X25519 and ML-KEM-768 together, so both have
to be broken. This covers approving a device, sharing and recovery. The way
of joining the two follows X-Wing, an Internet-Draft at version 11 in
September 2026 and not yet an RFC, so its number goes in the format and can
be changed. A public key is 1216 bytes and a sealed key 1120. ML-KEM is not
in Kosmos's kits today, nor is the SHA-3 it needs; both are step C1.

**Signatures are Ed25519 only.** They would need replacing once a large
quantum computer exists. A recording made today does not help to forge one
later, so this can wait, and the format carries a number for it too.

### Approving a new device

1. The new computer proves the password to the server and sends a hash of
   its public keys and a random number.
2. An old device is told. It sends its own public keys and random number.
3. The new computer sends what it hashed. The old one checks the hash.
4. Both work out six digits from everything exchanged and show them.
5. The person sees they match, types the old device's own password, and says
   yes. The old device seals the account key to the new one.

The hash comes first so that a dishonest server cannot try keys until the
digits agree. It gets one chance in a million, and a failure is visible.

### What the server can see

| It sees | It does not see |
|---|---|
| The email address | The password |
| How many items there are, how big, when each changed | Names, folders, types, contents |
| Which collection each is in: drive, photos, passwords and so on | Which site or server a password is for |
| Each device's public key, when it connects, its internet address | The device's name, which is encrypted |
| Which accounts share with which, and how much | What is shared |

Sizes are rounded up so that a file is harder to recognise by its exact
length. How coarsely is to be measured against the space it costs.

A dishonest server can also refuse to answer, lose things, or show an old
state. Changes are signed by the device that made them and numbered in one
sequence, and each device remembers the last number it saw, so going
backwards is noticed. A brand new device has nothing to compare with except
what the approving device tells it, so that device sends the number too.

---

## When things go wrong

**The password is forgotten.** Any signed-in device can set a new one after
asking for its own login password. With no device, the recovery key does it.

**Every device and the recovery key are lost.** The files cannot be opened
by anyone, ever. The window says so when the key is made. A new account can
be made with the same email address after the old one is erased.

**A device is lost or sold.** *Remove This Device* does three things:

1. The server refuses that device from then on.
2. The remaining devices make new account and collection keys, sealed to
   each of them and to the recovery key. What is written later cannot be
   read with the old keys.
3. If the lost device ever connects, it is told to erase its copy.

What it had already brought stays readable to whoever has it, until then or
for good. Files are not encrypted again, because the lost device already had
the old ones. Passwords it held should be changed where they are used, and
the window lists them. An encrypted `/Home`, planned separately for after
Release 1, is what protects a stolen disk.

**The same file changed in two places.** The server takes a change only if
it names the version it replaces. The first to arrive keeps the name. The
second is kept beside it, marked *Two versions*, with the device's name and
the time. Nothing is merged or thrown away. If one device deleted a file and
another changed it, the change wins.

**No network.** Files already here open and save as usual, and changes wait
in a list on the disk that survives a restart. Files only in the cloud say
that opening needs a network. An open gives up after a stated wait and says
so; Tracker never waits, because names are always local.

**Large files.** A file travels in pieces of 4 MB. An interrupted one goes
on from the last piece. A new version of a file sends only the pieces that
changed, which needs the unchanged pieces to keep their old keys: the new
version's record lists each piece with the key it was sealed under. Adding a
byte at the front moves every piece, and all of them are sent again. Cutting
by content would avoid that and tells the server more about the file, so it
is left out until somebody misses it.

**Something is deleted.** It goes to *Recently deleted* for 30 days. Emptying
it asks the server to erase at once, but the server still waits out the 30
days, so a stolen device cannot destroy everything in a minute. The person
is told so. Deleting the whole account waits 7 days.

**The space runs out.** The space counted is the encrypted bytes, versions
and deleted files included. A full account keeps working: new files stay on
the computer as *Waiting to be sent, the cloud is full*. Nothing is erased
to make room.

---

## The keyring's rule

`keyring.md` says: "Syncing between machines. Each machine's keyring is its
own", listed under what is *not here, and why*. Kosmos Cloud changes that,
and it should be changed on purpose. If decision 4 is yes, `keyring.md` is
corrected in the same commit.

What the rule protects today is that the secrets are in one process and in
one file on one disk. The design keeps as much of that as it can:

- **The keyring does the encrypting.** It seals each entry under the
  passwords' collection key, which it holds, and hands out sealed records
  through a new `cloud` door. The programs that carry them never see a
  password. `cloudfs` is handed the drive's key and never the account key.
- **It is off until asked for**, on each computer.
- **It needs a login password.** Today the key to the keyring's file is on
  the same disk unless a login password is set. Copying every password onto
  a second such disk doubles what can be stolen, so the switch asks for a
  login password first.
- **What belongs to one machine stays.** Of the kinds in `keyproto.h`:

| Travels | Stays |
|---|---|
| Shares, Wi-Fi, web sign-ins (when they exist), Mail, SSH passwords, IRC, model services | Bluetooth pairings, VPN private keys, SSH identities, this machine's own sharing passwords |

An SSH identity or a VPN key names one computer. A copy on two makes it
impossible to turn one of them off.

When two devices change the same password, the later to arrive is used and
the other is kept for 30 days.

---

## Settings

`prefs.lua` keeps every application's settings as text in
`/Home/Preferences`, one file each, and is the only code that names the
folder. So no application changes.

- Each **key** in a file is compared with what it was at the last exchange.
  Keys changed on one side only are taken. For one changed on both, the
  later to arrive is used.
- A setting put back to its default leaves the file, so its removal has to
  travel as a change.
- Settings about the machine stay: the screen, sound, network, power. They
  are in `/Home/Preferences` today; `multiuser.md` moves them to
  `/System/Settings`, and until that is built the library keeps a list of
  the names that stay.
- Caches and lists of recent files are left out.

Mail's accounts are folders in `/Home/Mail`, each with an `account` file.
Only that file, the rules and the signatures travel; the messages stay with
the mail provider, and the password goes with Passwords. Favorites are files
with attributes in `/Home/Favorites`, and travel as records.

**Photos.** With the switch on, pictures are kept in `/Cloud/Photos`, so
they are drive files and need no second mechanism. The switch offers to move
those in `/Home/Photos`.

---

## The architecture

### Every piece, and what supplies it

| Piece | Supplied by | |
|---|---|---|
| The drive as a place, `/Cloud` | `cloudfs`, a server in C speaking `diskproto.h`, as `smbfs` and `sftpfs` do | New |
| The record of what is where: names, versions, states, what waits | `cloudstore.c` inside it, which also compiles on the Mac for tests, as `kfs.c` does | New |
| Copies on this computer | `diskfs`, through a door of its own made as the Keyring's is (`diskdoor.h`) | A new door |
| Encrypting contents and names | Crypto Kit: AES-256-CCM, HKDF, Ed25519, X25519, Argon2id | Exists |
| ML-KEM-768, SHA-3 and SHAKE, and the joined sealing | Crypto Kit. The TLS and SSH Kits want ML-KEM too | New |
| Random numbers | `SYS_ENTROPY` and the kit's generator | Exists |
| HTTPS that sends and receives in C | `httpc.c` with `netclient` and the TLS Kit, as `tiles.c` uses them | Exists for GET. PUT and POST with a source are new |
| Account key, device keys, sealing passwords | The keyring | A new door, two new kinds |
| Settings, Mail's accounts, favorites, *Carry On*, the clipboard | `cloudd`, a background program in Lua, as `maild` is | New |
| Reading and writing settings | `prefs.lua` | Exists |
| One door for applications: state of a file, share, sign in | `/Kosmos/Libraries/cloud.lua` over `cloudproto.h` | New |
| The sidebar row | `sidebar.lua`, shared by Tracker and the panel | One row |
| The *Where* column, the buttons for a file | `fileview.lua` and Tracker, asking `cloud.lua` | Small changes |
| Something changed in a folder | `DISK_OP_WATCH` and pulses, by `folderwatch.c` | Exists |
| "A new device wants to sign in" | The notification server, whose notices have buttons | Exists |
| Devices on the same network | `mdnsd` and `mdns.lua` | Exists; a new service name |
| Letting them in | The firewall's rules | A new rule, only while the switch is on |
| The Kosmos Cloud window | `ui.lua`; nothing in it but the window | New |
| The clipboard's contents | The clipboard as redesigned in `clipboard.md` | Waits for that |
| An application's own folder in the cloud | A narrowed door, `confine.md` | Waits for that |

**Asked of each piece, does another application want it?** ML-KEM and
sending over HTTPS in C are wanted already and go in their kits. The local
copies and their states belong to one server. `cloud.lua` is a library
because Tracker, the Open and Save panel, Write and Photo Viewer all use it.
The window holds nothing they would want.

**Asked the other way, does something supply it?** The store could have been
SQLite, but in the tree that is JetSki's, and what `cloudfs` keeps is a
table of items and a journal of changes, near to what `keyfile.c` and
`packflat.c` do. If the measured cost of many small files says otherwise,
SQLite is the second choice.

### Why a place of its own

A folder in `/Home` that a program watches would need no new server. It was
the first idea, and two facts in the tree are against it. A watch covers one
folder and none below it. And a file that is only in the cloud has nothing
on the disk to open: the disk server would have to know about the cloud, or
an application would find an empty file.

A server that owns the place sees every write as it happens and can bring a
file when it is read. `/Cloud` is an eighth name at the root, where
`layout.md` says there are seven, so it is decision 3.

### Messages and regions

| By message | In a region |
|---|---|
| Open, list, rename, what state a file is in | File contents, both ways, in the caller's own region |
| Bring this, keep this, remove this | Encrypted pieces between `cloudfs`, TLS and the network stack's rings |
| Sealed passwords and settings, a few hundred bytes each, asked for one by one | A clipboard's picture |
| "Something changed", as a pulse | |

Reading a file that is here hands the caller's region on to `diskfs`, so
`cloudfs` copies no bytes.

### C and Lua

C: `cloudfs`, the keyring's part, ML-KEM, the HTTP client. They run for
other processes or loop over bytes. Lua: the window, `cloud.lua` and
`cloudd`, which compares small tables of text a few times a minute.

`cloudfs` answers from what it has. A thread that waits on the network holds
the reply of the caller who asked for that file and of nobody else, as
`sftpfs` does. No window of Tracker's asks it anything in a repaint.

Init starts it and starts it again if it dies (`restart.md`). What waited to
be sent is on the disk.

### The busiest path

The first time a large file is opened, or the first sending of a full drive.
A film of 1.8 GB is about 430 pieces:

1. The network stack puts packets in a shared ring.
2. The TLS Kit decrypts them inside `cloudfs`.
3. `cloudfs` checks and decrypts the piece.
4. It writes the piece to the disk, and to the caller's region if that part
   was asked for. A film starts before all of it is here.

There is no Lua on it. The network should be the slow part. The encryption
was measured for SMB on this Mac (`testing.md`), for AES-128 in the same
mode: 0.8 ms a megabyte with the processor's AES instructions, and 15 ms
without, on an ARM core. The kit uses those instructions on x86-64 only. So
on a PC the film's decryption is seconds, and on a phone it would be near
half a minute of processor time. **The Crypto Kit needs ARM's AES
instructions before the phone does.** AES-256 is somewhat slower, and GCM may
be faster than CCM; both are to be measured.

The other hard case is thousands of small files, where each one's round trip
costs more than its bytes. Records are sent many to a request, and small
files several to one. How many is to be measured.

### What the phone adds

It runs the same servers and libraries, built for AArch64. It differs in
what it does by itself: large files wait for Wi-Fi, photos keep a small copy
here and the full one in the cloud, and its screens are `mobile.md`'s.
Kosmos on a phone comes after Release 1 and has not been decided. Everything
up to C10 works between two computers.

---

## The server

One program with no Kosmos in it, running on an ordinary Linux machine. It
does five things: keeps accounts, checks signatures, stores numbered records
and pieces, says when something changed, and counts space. Changes are heard
by a request the server holds open until there is something to say, so a
device needs no open port.

- **Written in Go**, as one file to copy to a machine, with SQLite for the
  records. Decision 5 is this; the other choice is C.
- **Pieces** are plain files in a folder, or objects in a store that speaks
  S3.
- **Its description is a document**, `cloud-protocol.md`, written in C2, so
  somebody else could write another server.
- **It is tested as a hostile one.** The tests run a version that lies.

**Running your own** is the program, a folder and a name on the internet
with a certificate from Let's Encrypt. At home behind a router it needs a
port opened or a VPN; `wgd` has one already. Later it could run in a Kosmos
sandbox. Moving an account to another server copies encrypted records and
decrypts nothing.

### What it would cost

These are estimates, from prices read on 27 December 2026.

| | Price | Source |
|---|---|---|
| Backblaze B2 storage | $6.95 a month for each TB; the first 10 GB free; downloads free up to three times what is stored | backblaze.com/cloud-storage/pricing |
| Hetzner Storage Box, 1 TB / 5 TB / 10 TB | €3.20 / €10.90 / €20.80 a month before tax | hetzner.com/storage/storage-box |
| A small rented machine for the program | About €5 to €10 a month | Estimate; other sites report €5.49 for Hetzner's smallest, not confirmed on Hetzner's page |

- For Diego and a few friends, 1 TB: about €10 a month.
- For 1,000 people using 3 GB each, 3 TB: about $21 of storage and a
  machine, so €30 to €40 a month, and a second copy of everything adds the
  storage again.

Hetzner says a Storage Box's data is not mirrored to other servers, so a
second copy is needed there.

Running a public server also means answering people who lost their key,
complaints about what is stored, the law on personal data, backups that have
been tried, and being there when it stops.

---

## Steps

The order is the roadmap's: the account and the server, settings, passwords,
the drive, signing in to applications, then what the phone adds. Each step
is of use or can be tested by itself.

| Step | What | What proves it |
|---|---|---|
| **C1** | SHA-3, SHAKE and ML-KEM-768 in the Crypto Kit; the joined sealing with X25519 | FIPS 202 and 203's vectors on the Mac, native and through Rosetta; X-Wing's own vectors; a changed ciphertext gives a different secret |
| **C2** | `cloud-protocol.md`, and the server: accounts, devices, records, pieces, changes, space | Its own tests; the host suite creates an account and stores and reads a record; two devices replace the same version and one is refused |
| **C3** | `httpc` sends: PUT and POST from a source in C | A 100 MB body arrives with the right SHA-256; the connection cut halfway goes on |
| **C4** | The keyring's part: account and device keys, the recovery key, creating and approving, from the prompt | Two QEMU machines and the server: one creates, the other is approved, both hold the same key. A server that swaps keys gives different digits |
| **C5** | The Kosmos Cloud window: create, recovery key, sign in, approve, devices | A suite presses every button; each view beside `cloud.html` |
| **C6** | `cloudd` and settings, then favorites and Mail's accounts | A look changed on one machine appears on the other; different keys changed on both are both kept; the screen's size stays |
| **C7** | Passwords | A share remembered on one is signed in to on the other. A search of the server's disk, the network's bytes and `cloudd`'s memory finds no password |
| **C8** | `cloudfs`: files, states, opening what is only in the cloud, offline | Files written, renamed and deleted on one appear on the other; a machine killed while sending loses nothing; `make stress` with it on |
| **C9** | Tracker and the panel: the row, the column, *Two versions*, earlier versions, *Recently deleted* | A suite makes a conflict and chooses; beside `cloud.html` |
| **C10** | Removing a device and changing keys | The removed machine is refused, and cannot open what is written after |
| **C11** | Sharing a folder | Two accounts; after stopping, the second cannot open what is new; a swapped public key changes the six words |
| **C12** | Photos; passing files directly on one network | A picture crosses with the server turned off |
| **C13** | Signing in to applications | A test application gets its name and folder and is refused everything else |
| **C14** | *Carry On* and the clipboard | A letter opens at the same place; the clipboard is off by default |
| **C15** | The phone | With `mobile.md` |

C1 is on the roadmap already, for the check of every connection against
quantum computers. C3 is wanted by Mail and by backups.

**What else it depends on.** C13's folder needs `confine.md`. C14 needs the
clipboard redesigned. Several people on one computer need `multiuser.md`; if
that comes later, one account belongs to the computer's one person. None of
them holds back C1 to C12.

## Risks

- **A mistake in the encryption is silent.** Everything looks right and is
  not safe. Hence published constructions, their vectors, a server that lies
  in the tests, and somebody outside reading `cloud-protocol.md` before other
  people's files are in it.
- **Losing files.** This is worse than being slow. Until it has been used for
  months, the drive should hold copies of things kept elsewhere.
- **People will lose both devices and paper.** Some will be angry, and
  nothing can be done for them.
- **Approval needs a second device awake.** Somebody with one computer will
  need the paper to add a second one if the first is broken.
- **A bad program on the computer reads what the person can read.** The
  cloud makes no difference to that; `confine.md` does. Until it is built,
  any program given `/Cloud` could read all of it, as it can `/Home` today.
- **A public server is a promise to keep it running.**

---

## Diego's decisions

**Agreed 27 December 2026** ("Yes to all"): the design, and each of these as
recommended. The four asked by name were 1, 4, 6 and the design itself.

1. **Who runs and pays for the server.** *Recommended*: a server on a small
   rented machine for Diego and people they invite, at about €10 a month, and
   the program given to anyone who wants their own. A public one is decided
   after months of use. Until then the mockup's choice "Kosmos's server"
   means that one.
2. **What opens the account on a new computer.** *Recommended*: the password
   and a yes on another device, or the recovery key. The other way is the
   password alone, as most services have it: easier, and then the server
   holds the account key sealed under the password, so whoever steals the
   server can guess at it for as long as they like.
3. **Where it is.** *Recommended*: `/Cloud`, an eighth name at the root. The
   others are `/Home/Cloud`, which hides that it is another server, and
   `/Network/Cloud`, which puts it among things that go away.
4. **Passwords leave the machine, encrypted.** This changes the keyring's
   rule. *Recommended*: yes, off until turned on, only with a login password
   set, and with Bluetooth, VPN keys and SSH identities staying.
5. **What the server is written in.** *Recommended*: Go, because it is one
   file with HTTPS in it, and memory mistakes in a program open to the
   internet are the ones to avoid. C keeps one language and shares the
   Crypto Kit.
6. **Nobody can reset an account.** *Recommended*: yes, said plainly when
   the recovery key is made, and the key must be typed back in part before
   going on.
7. **Two versions of a file.** *Recommended*: keep both and ask. The other
   way is the last one wins, which loses work without telling anyone.
8. **How long versions and deleted files are kept.** *Recommended*: 30 days,
   counted in the space used, and a device cannot shorten it.
9. **How much space to begin with.** *Recommended*: 5 GB on a shared server,
   and no limit on a person's own.
10. **A window of its own.** *Recommended*: yes, Kosmos Cloud, with a row in
    Preferences that opens it. It has five pages, too many for one of
    Preferences'.
11. **Photos kept in the drive.** *Recommended*: yes, in `/Cloud/Photos`,
    offering to move those already in `/Home/Photos`.
12. **The clipboard between devices.** *Recommended*: later, off by default,
    and never for what is copied from Passwords.
13. **What comes first after Release 1.** *Recommended*: C1 with the check
    against quantum computers, and an encrypted `/Home` before C8, since the
    drive puts more on every disk.
14. **Somebody outside reading the encryption's design** before anyone but
    Diego uses it. *Recommended*: yes.
