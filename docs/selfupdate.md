<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos updating itself

Diego, 30 December 2026: "I want a way for you to keep pushing updates and I
can put them on the t14 and try new builds", "Can't we just use some sort of
self updating with the packages system for new kernels and else as well?"

R1-28 in `release1.md`. U1 built in 0.12.527 (`testing.md` 18.1436); the rest designed.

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
| Where the builds are | a GitHub release for development builds | Diego's word on it being public |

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
4. Once the desktop is up, `init` tells `updated`, which makes it the good one.

A start that hangs is ended by the power button, and the next one is the old
Kosmos, since step 2 came before it.

## Who may write it

`updated` holds the only door that writes the start-up partition, and only that
partition. It checks the signature and the sums itself, from the region it was
given, before it writes a block, and reads back what it wrote. So a
program that reaches it can offer it a Kosmos and cannot make it take one that
is not signed. It refuses one older than the one running unless a person asked
to go back. Downloaded bytes travel in a region; a message says where they are.

## Steps

- **U1** The image's two places, and the loader's choice, held by OVMF: a good
  one tried and kept, one that never reaches the desktop, one with a wrong
  byte, a choice file torn in the middle.
- **U2** `updated`, and its controls: no signature, a wrong one, a wrong byte,
  an older one, the power going at each write.
- **U3** The system in the packages' index, `pkg update` and Packages, and the
  applications of a build installed with it.
- **U4** On the T14: an update taken, and a bad one gone back from.
