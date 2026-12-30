<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos updating itself

Diego, 30 December 2026: "I want a way for you to keep pushing updates and I
can put them on the t14 and try new builds", "Can't we just use some sort of
self updating with the packages system for new kernels and else as well?"

R1-28 in `release1.md`. U1 built in 0.12.527 (`testing.md` 18.1436), U2 in 0.12.528
(18.1437), U3 in 0.12.529 (18.1438); U4 to do.

## What a person can do

- See that a new Kosmos is offered, in Packages and at login, as for any
  package, with what changed.
- Install it from any network. The one running keeps running.
- Restart into it. If it does not reach the desktop, the next start is the
  Kosmos from before.
- Go back to the one before by hand, in Packages.
- Get the applications made with that Kosmos in the same update.

## What supplies it

| Piece | Supplied by | New |
|---|---|---|
| The offer, the download, sizes and sums | `packages.lua`, `download.lua` | the system as a package |
| The signature | the Crypto Kit's Ed25519, `packages.KEY` | the key, which Diego makes |
| Writing it | the block servers' write endpoint | `updated`, a small server in C |
| Two places and the choice | the start-up partition | two more files, and the loader reading them |
| Where the builds are | a GitHub release for development builds | agreed 30 December 2026: they may be public, with none of his files in them |

## On the stick

The start-up partition is 192 MB and a Kosmos is about 50. It gets a second
place for one, `\boot\second.bin` with its sums, each place of 80 MB, and `\boot\choice`, which says
which place is the good one, whether the other is to be tried, and each one's
size. The image makes all three at their full size and in one piece, so
an update writes over a file's own blocks and never changes the filesystem.

A stick written before this needs one last `tools/mkusb.sh IMAGE --keep-home`.

## Starting

1. The loader reads `choice`. With nothing to try it loads the good one.
2. With one to try, it first writes that it has been tried, and then loads it.
   If the firmware will not write the file, it loads the good one.
3. One whose sums do not match is not started; the good one is.
4. Once the desktop has been up for ten seconds, `system started`, which the
   shell runs on such a start, tells `updated`, and that one becomes the good
   one. `updated` takes the word from that file in the image and no other.

A start that hangs is ended by the power button, and the next one is the old
Kosmos, since step 2 came before it.

## Who may write it

`/Devices/update` is `updated` (`user/servers/updated.c`), and only a program in
the image that declares `needs update` is handed it. It copies the offered
Kosmos into its own memory first, so nobody can change it between the check and
the write. Then it checks the signature and the sum, writes the spare place,
reads it back, and only then records it as the next to try. It finds the stick
by `/Home`'s partition, which is on the same one. A program that reaches it can
offer it a Kosmos and cannot make it take one that is not signed, and it never
takes one older than the one running: going back is to the one already on the
stick, and only when that one is whole.

What is signed is five lines beside the Kosmos: what it is, the processor, the
version, its size and its SHA-256 (`updatesign.h`).

`updated` holds the sticks' write door, which reaches the whole stick except
the partitions the disk servers guard. The drive server holds the same one.

## Offering one

`make system-offer`, or `tools/system_release.py`, signs this build and puts it
beside the packages: `kosmos.txt`, a package's facts, with its signature, and
`kosmos.zip`, with the Kosmos and its signed statement. The facts are signed for
every server, a plain address on the local network included. It is asked for by
name and never part of a build, since every machine served is told.

On the machine it is a package called `kosmos`, for `pkg`, for the Packages
window and for the update at login, which says so and installs nothing: a
restart is a person's. A machine with no room for a second one is not offered
it, and one started from the network is not told at login. A download cut short
goes on from where it stopped.

## Steps

- **U1** The image's two places, and the loader's choice, held by OVMF: a good
  one tried and kept, one that never reaches the desktop, one with a wrong
  byte, a choice file torn in the middle.
- **U2** `updated`, and its controls: no signature, a wrong one, a wrong byte,
  an older one, the power going at each write.
- **U3** The system in the packages' index, `pkg update` and Packages, and the
  applications of a build installed with it.
- **U3b** From GitHub, agreed 30 December: at login the
  packages are asked only of a server the start names, so a stick away from home
  is offered a new Kosmos when Packages or `pkg update` is opened, and never at
  login. After an update whose protocols differ, its applications come from that
  version's own release, and do not open until they have.
- **U4** On the T14: an update taken, and a bad one gone back from.
