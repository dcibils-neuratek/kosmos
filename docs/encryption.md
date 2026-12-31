<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# The disk encrypted

**Parked on 31 December 2026.** Diego: "let's park it for now as it will add
complexity to our daily testing". He is thinking about the four questions.
Only the cipher, E1, is built, and nothing uses it.

He asked for it on 30 December (R1-30: "we need the encrypted file system
soon"). The windows are drawn in
`docs/encryption.html` and the parts in `docs/encryption-architecture.png`.

The cipher was agreed on 27 December: AES-256-XTS, the password through
Argon2id, and a recovery key of 256 random bits.

## What a person can do

- Turn encryption on for `/Home`, when setting up a computer or later, and
  keep working while the disk is changed over.
- Type one password when the computer starts. It opens the disk, the saved
  passwords and the desktop.
- Get back in with a recovery key when the password is forgotten.
- Change the password in a second, whatever the disk's size.
- Make a new recovery key, which ends the old one.
- Turn encryption off.
- Start a computer that is somewhere else and type its password from here.
- See whether each drive is encrypted, in Drives and in Preferences.

## What it protects

| Somebody has | They get |
|---|---|
| A computer that is off, its disk, or a stick you lost | Its size, the hint, the keyboard layout and the computer's name. No file, name or folder |
| A computer that is on, at the lock screen | Nothing from the keyboard. The key is in memory, and somebody with the right equipment can read memory |
| Your password | Everything |
| A copy of the disk from last month and one from today | Which 4 KB pieces changed |

It does not notice somebody changing the encrypted disk, who could damage a
file and could not choose what it says. It does not protect the start-up
partition, which holds Kosmos itself and nothing of yours: somebody could put a
false Kosmos there that keeps your password. Secure Boot is the answer to that,
and it is after the release (`security.md`).

A disk changed over in use has one more limit. A stick or an SSD moves blocks
around, so old pieces of files from before may stay in places Kosmos cannot
reach. A disk encrypted from its first day has none. The window says so.

A program that reads the raw disk gets encrypted blocks. Today every program is
given that door (`security.md`), so this closes a way round `/Home`'s own rules.

## What supplies it

| Piece | Supplied by | New |
|---|---|---|
| AES-256-XTS | the Crypto Kit, over BearSSL's AES | `xts.c`: the processor's own AES instructions where it has them, `aes_ct64` elsewhere |
| The password made into a key | the kit's Argon2id: 64 MB, passes measured on the machine | - |
| Checking the password, and the waits after wrong ones | the keyring | it opens the disk's key as it opens its own |
| Blocks in and out | `diskfs`, `sandboxfs`, `modelsfs`: one program, three times | a layer under `kfs_disk`'s `read` and `write` |
| The filesystem | `kfs.c` | nothing: it does not change |
| The disk's header | - | `diskseal.c`: reads, writes and checks it, on the Mac as well |
| Asking at the start | the window manager's lock | one more state, before `/Home` is there |
| Asking from afar | `telnetd` | asked before `/Home` is there |
| The switch and the recovery key | Preferences' Lock page, the window manager's sheet | a row and a sheet |
| A disk image on the Mac | `tools/kfs.lua` | `--password` read from the keyboard |

`diskseal.c` and `xts.c` are for any drive, so an encrypted stick is the same
code later.

## On the disk

The first block of the partition is Kosmos's header, in the clear:

- what it is, its version, a random name for the disk, and a count that goes up
  with each change
- how far a change-over has got, when one is under way
- what the password screen needs before it can read anything: the computer's
  name, the hint and the keyboard layout
- two locks. Each holds the disk's key, sealed with AES-256-CCM. One opens with
  the password through Argon2id, with its own salt, memory and passes. The other
  opens with the recovery key through HKDF
- a SHA-256 over all of it

The disk's key is 512 random bits, two AES-256 keys, made on the machine. It is
never derived from the password, so a new password rewrites one block.

A second copy of the header is near the end of the partition. A change writes
the second, waits for the disk, and writes the first. The copy with the higher
count that is whole is the one used, so a power cut leaves the old or the new.

**Every other block stays where it is.** `kfs`'s first block, which the header
took the place of, goes to a reserved place beside the second header, and the
layer sends block 0 there. Nothing in `kfs` knows. The number that goes into XTS
is the block's own number on the partition, so two equal blocks look different.

## A disk already in use

The change-over needs about 300 free blocks at the end of the partition, a
little over 1 MB. Files there are moved first, by `kfs`, in ordinary transactions.

1. The header's second copy, then `kfs`'s first block in its new place, then the
   header in block 0. From here the disk is an encrypted one with nothing changed
   over yet.
2. A megabyte at a time from the start: read, encrypted, written to a spare
   megabyte in the reserved place; the disk is told to write out its cache; the
   header records which one; it is written in place; the header records it done.
3. When the last is done, the spare megabyte is filled with random bytes.

**A power cut at any moment loses nothing.** If the header says a megabyte was
being written, it is written again from the spare one. Otherwise the disk is as
the header says. Blocks before the mark are read with the key and blocks after it
without.

It goes on in the background and gives way to everything else: one megabyte,
then whatever was asked for meanwhile. It goes on by itself after a restart.
Empty blocks are done as well, since they hold what was deleted.

Turning it off is the same walk the other way.

It costs two writes for every block. How long that takes is to be measured: the
T14's stick is the slow case (`release1.md` R1-24), and the window shows the
time left from what this disk has done so far.

## Starting

Today the desktop opens by itself (`login.md` D19), and `/Home` is read before
that. With an encrypted disk:

1. `diskfs` finds the partition by its header. It answers every request for a
   file with "locked", at once, and never makes the caller wait.
2. init starts what does not need `/Home`: the drivers, the network, the window
   manager. What reads `/Home` is held back: the keyring's own file, Packages,
   Startup items, automations, the servers a person turned on.
3. The window manager draws the password screen from what is in the image, with
   the layout, the name and the hint from the header.
4. The password goes to the keyring, as at the lock today. The keyring reads the
   header, does the slow sum and opens the disk's key. A wrong password waits as
   it does now: three free, then 5 seconds up to 5 minutes.
5. The keyring hands the key to `diskfs` over a door only those two hold, and
   forgets it. The same password then opens the keyring's own file, so it is
   typed once.
6. init starts what was held, and the desktop opens.

`diskfs` keeps the key in its own memory until the computer is off. Super+L locks
the screen and leaves the disk open, as the keyring stays open today, so Mail
goes on fetching.

**A computer that is somewhere else** waits at step 3. The network is up, by
cable or by what the firmware started: a Wi-Fi password is on the encrypted disk,
so Wi-Fi cannot join before it is open. `telnetd`, where the boot line starts it,
asks the same password and opens the same door. The password crosses the network
in the clear, as Telnet's does today. SSH would not, and needs its own key before
`/Home` is there: it is a later step.

An older Kosmos does not know the header. It passes the partition over and starts
with no `/Home`, and it never formats one, since the block is not blank. So going
back to a Kosmos from before this shows an empty desktop until the newer one is
started again. The window says that before it begins.

## The recovery key

Shown once, when encryption is turned on: 56 letters and digits in fourteen
groups of four, the last four a check on the rest, with no 0, O, 1 or I. The next
step asks for two of the groups, so nobody goes on without having written it
down. It can be saved to a stick or printed from another computer, and never to
the disk it opens.

It is typed at the password screen in place of the password, and a new password
is chosen there. That opens the disk. The saved passwords in the keyring were
sealed under the old password, so the recovery key opens them too only if the
keyring's key gets a second lock, as the disk's has. It does, in the same step.

**With both lost, the files are lost.** Nobody can open them, Kosmos included.

## The busiest path

Every block read or written, by every program. `device_read` asks the driver,
which puts the blocks in the disk server's region, and copies them to where
`kfs` wants them. The layer deciphers as it copies, so nothing is moved twice.
Writes are the same the other way. No byte crosses in a message, and nothing here
is Lua.

The processor's AES instructions can work on several pieces at once. BearSSL's plain C
is constant-time and much slower, and it is what an ARM machine gets until its
own instructions are used.

**Measured on the M700** (`cryptobench`, 0.12.543), one processor:

| | Writing | Reading |
|---|---|---|
| The processor's own AES | 2,270 MB/s | 2,220 MB/s |
| Plain C | 99 MB/s | 77 MB/s |

A single 4 KB block costs 2 microseconds. A long read is the case to watch: on a
disk giving 500 MB/s, deciphering after each piece has arrived would take it to
about 410. Deciphering one piece while the next is on its way would hide that,
and E2 measures whether it is needed. The aim is that Disk Benchmark changes by
less than a tenth. A machine without the
instructions says it will be slower before it begins.

## Steps

| | What | Held to |
|---|---|---|
| E1, built | `xts.c` and its speed | IEEE 1619's vectors, the vector code against the plain, the M700 |
| E2 | `diskseal.c`, the header and the layer under `kfs` | `test_kfs.lua`'s questions asked again through the layer; every block of an image searched for a file's words |
| E3 | The change-over | the power cut at every write, on the Mac, as `kfs`'s journal is |
| E4 | The start: held services, the password screen, one password for both | a guest, and `/Home` on a stick |
| E5 | Turning it on and off, the recovery key, Drives | the pages beside `encryption.html` |
| E6 | From afar over Telnet; `tools/kfs.lua` | the M700, restarted from here |
| E7 | Attacked: damaged headers, a header from another disk, an older header put back | `test_broken` |

E1 to E3 touch no running machine. The first real disk is a spare stick, then the
M700's `/Home` after a copy of it is made, and the T14's last.

## For Diego

1. **When is it offered?** Recommended: when the password is first chosen, as a
   box in the same sheet, ticked on a laptop and unticked on a desktop computer.
   On computers in use, in Preferences.
2. **The password at every start.** An encrypted disk cannot sign in by itself,
   so *Sign in automatically* goes away on that computer. Recommended: yes. A
   key kept on the machine to avoid it would protect only a disk taken out of it.
3. **A computer started from afar** asks over Telnet, on the local network.
   Recommended: yes for now, and SSH later.
4. **The other drives.** `/Sandboxes` and `/Models` use the same code.
   Recommended: `/Sandboxes` with `/Home`, since Linux and Android keep
   sign-ins there, and `/Models` never, since models are public files.
