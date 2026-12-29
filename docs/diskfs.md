# `diskfs` in C, and speaking a declared shape

Written on 29 September 2026, before any of it is built, as `threads.md` was.
Diego the same day: "`diskfs` to a declared protocol and C" - yes, now -
and "push it and go on with diskfs".

## Why, in one paragraph

`CLAUDE.md` said it would move "when Disk Benchmark says that is where the
time is". It says so now. After the byte path went to C and the disk server
learned to keep its small reads (`testing.md` 18.270, 18.271), a random 4 KB
read of `/Home` under QEMU is 297 to 329 us, and a request that touches no
disk at all is 137: **about 45% is the round trip** - the namespace, the IPC
and a Lua table marshalled through `sys.pack` on both sides - **and 38% is the
path walked twice in Lua**, each directory's entries unpacked into tables each
time (18.273). The bytes are no longer the cost. What is left is the server
being a Lua process that speaks tables, which is what every other server here
stopped being, one at a time.

## What there is

- `user/lib/kfs.lua`, 2060 lines: the format - a superblock, a bitmap,
  128-byte inodes of up to twelve extents, directories as ordinary files,
  attributes in a block of their own, a journal of 256 blocks whose commit
  is checksummed with FNV-1a - and every operation on it: mount, mkfs,
  recover, begin / commit / rollback, find and the walk with names folded
  (`design.md` 8.3c), read a range into a region, write a file from one,
  store, mkdir, unlink, rename, attributes, stamps.
- The disk server, `diskfs_main` and `diskfs_handlers` in `init.lua`, about
  a thousand lines: nine requests (`list`, `read`, `write`, `delete`,
  `rename`, `mkdir`, `getattr`, `setattr`, `query`), three names that are not
  files (`.super`, `.device`, `.format`), the attribute index `query`
  answers from, the stick's partition behind the USB driver (`stick_home`),
  the block cache and the device's counters.
- `tools/test_kfs.lua`, 87 checks on the Mac - the journal's power-loss
  instants among them, chosen rather than hit by luck - run twice, the second
  time through the block cache. And `tools/kfs.lua`, the host tool that makes
  the QEMU disk and the stick's `/Home` with the same `kfs.lua`.

## The line this has to respect

- **A server receives exactly what it expects** (`CLAUDE.md`): the requests
  become a declared shape, `user/include/diskproto.h`, as `/Devices/audio`
  has, and a malformed one cannot be expressed.
- **The host testing goes with it rather than being given up** (`CLAUDE.md`,
  on this very move): the C core compiles on the Mac, and the same 87 checks
  hold it.
- **One implementation of the format.** Two - a C one in the machine and a
  Lua one in the host tool - would be two readings of one layout to keep in
  agreement, which is how a filesystem corrupts something that was fine.
- **Policy in C costs the shape of its bug.** The index is exact-match
  equality on attributes and small; it moves too, and scans rather than
  indexes if that is what keeps it small.

## The steps, each lived with before the next

1. **`kfs.c`: the format and its operations in C** - **done 29 September**
   (`testing.md` 18.279). `user/servers/kfs.c` and `kfs.h`, beside
   `fat_decode.c` and for its reason: no system calls, no Lua and no
   allocator, so the same file compiles on the Mac and on both boards. It
   reads and writes through a disk it is handed as **two functions, not the
   four this said**: `kfs.lua` has four because a Lua program cannot hold a
   pointer to a region, and in C a region is mapped memory, so a read into
   one is a read into a pointer - the whole blocks go from the disk to where
   they belong, and only a block entered or left part way passes through a
   block of the core's own. Everything it works in is a `struct kfs` its
   owner provides, about two megabytes: the transaction's 254 blocks and a
   directory being edited, up to a megabyte of it. Attributes stay the bytes
   `sys.pack` makes, opaque to the core.

   **Held on the Mac by the same 87 checks** - the host's Lua with the core
   in it as `require "kfsc"` (`build/host/kfs-lua` then, `build/host/lua`
   itself since step 2), answering as `kfs.lua` does, and
   `test_kfs.lua` run against it with `KFS_IMPL=c`, with and without the
   block cache. One check differs and says why: a window of a file is one
   disk call from the Lua and at most three from the C, its run and its two
   part-blocks. **And held to the Lua block for block** by
   `tools/test_kfs_cross.lua`: 293 operations run four ways over a fresh
   disk - all by the Lua, all by the C, taking turns, at random - must leave
   the same disk and come out the same way, and each must read the same
   tree off it.

   **What writing it found.** Two holes in `kfs.lua`'s `rename`, both fixed
   in it the same day, since it is what the machine runs: a directory moved
   into itself through a path in another case - `/Home/a` to `/HOME/a/b/a`
   went past a check of the paths as typed, since the server puts a path in
   the disk's spelling only while it keeps an index, and took `/Home/a` and
   everything in it out of reach - and a rename to `..`, a name no path can
   reach. And a branch that can never run: `write_file` joins a new run onto
   the last extent when it follows it, and a run always ends at a block that
   is not free, so none ever does - left over from blocks taken one at a
   time; the C does without it.

   **Where the C is stricter**, each only where the Lua would fail anyway or
   do harm: a name is checked before anything is written rather than at the
   directory's write; a transaction that would change more blocks than the
   journal holds is refused at the write that would not fit rather than at
   the commit; and recovering is refused while a transaction is open, which
   nothing does.
2. **The host tool on the C core** - **done 29 September** (`testing.md`
   18.280). `tools/kfs.lua` runs on `require "kfsc"`, so the QEMU disk, every
   suite's disk and the stick's `/Home` are made by the C the disk server is
   moving to. **The host has one Lua**: `build/host/lua` is
   `tools/host_lua.c` - upstream's library, a `main` that runs a script as
   `lua.c` does, collector and all, and the core - rather than upstream's
   `lua` beside a second binary that every caller of the tool would have had
   to be told about; nothing here ever gave the host's Lua an option or a
   prompt. `KFS_IMPL=lua` makes a disk with `kfs.lua` for as long as it is
   there, and `tools/test_kfs_tool.py` runs every command the tool has both
   ways over 5 MB of real files and holds them to the same images and the
   same words. **The Lua's only user now is the disk server**, and step 4
   takes `KFS_IMPL=lua` and the comparison with it.
3. **The disk server in C** (`user/servers/diskfs.c`), on `kfs.c`, speaking
   `diskproto.h`: every request above, the three names, the stick's
   partition, the block cache (`blockcache.lua`'s rules, in C) and the
   counters; attributes read with a small C reader of `sys.pack`'s format
   (a type byte, then its payload - flat tables of names and values), which
   is what `query` needs. The namespace's side for a disk mount packs the
   struct in C, as `con.wait` does for the console, so no table is made per
   request on either side. Measured with Disk Benchmark before and after,
   and the random read's parts measured again (18.273).
4. **`kfs.lua` and `diskfs_handlers` removed**, and `blockcache.lua` with them
   if nothing else uses it. And **the drive server's own reading of the
   format** goes too: `drives_decode.c` recognises a Kosmos volume and counts
   its free blocks with a `struct kfs_super` and checks of its own
   (`kfs_super_from`, `kfs_free_in`), a second reading of the superblock and
   the bitmap written to `kfs.lua`'s layout; it should ask `kfs.h`, and the
   two headers cannot both be included in one file until it does.

   **Done 1 October** (`testing.md` 18.337). `user/lib/kfs.lua` and
   `blockcache.lua` gone - nothing used the cache but the Lua server, and
   Disk Benchmark loaded `kfs.lua` and never called it - and from
   `init.lua` the whole Lua disk server: `diskfs_handlers`, `/Home` on a
   stick's partition, the exit codes it died with and `diskfs_main`, 1,555
   lines that `main.c` had made unreachable by starting the C server before
   the interpreter opens. `kfs.c` exports what a reader that only
   recognises a volume needs - `kfs_super_decode`, held to every check a
   mount makes, and `kfs_bitmap_free` - and the drive server asks it, so
   there is one reading of the format; `kfs_free_blocks` counts through the
   same function. The tests that held the C to the Lua went with it -
   `test_kfs_cross.lua`, `test_blockcache.lua`, `KFS_IMPL` - and the host
   tool's test holds it to itself instead: every command run twice, the
   same images and the same words. Where the C's comments say `kfs.lua` has
   the reasoning, they name the revision that last had it.

Each step ends with `make test` green, the checks it added and their
controls, and the documents saying what it became. Step 1 is the largest and
the one everything rests on; it is also the one that can be finished and
held entirely on the Mac.

## Step 3, drawn before it is built

**The disk server in C, `user/servers/diskfs.c`, on `kfs.c`**, answering what
`diskfs_handlers` answers today - the same operations, the same answers -
and speaking a declared shape, `user/include/diskproto.h`. In three parts,
each gated and lived with:

**3a. The server, and the namespace's side in Lua** - **done 29
September** (`testing.md` 18.282): the whole gate passed with it, and
`arm-diskwire` holds its wire. The namespace speaks it
with `string.pack`, as it speaks `/Temporary` (`ram_request`) and `/Drives`:
the pattern this system has for a declared protocol, and nothing new to get
right in the same step as everything else.

- **Its own header, with `ramproto.h`'s conventions** - `drivesproto.h`'s
  reason, the other way round: `/Temporary` has `watch`, which the disk does
  not, and the disk has regions, `.super`, `.device` and `.format`, which
  `/Temporary` does not. A listing a page at a time at an offset, a read of
  bytes at an offset with `more`, an error as a number the namespace puts
  into words. Paths of 512 bytes rather than 256: a disk holds folders deep
  enough for a whole path to pass 256 with names of 64.
- **The operations**: `list`, `read` - into the region handed with it, or
  inline a page at a time - `write` - from a region, or inline - `delete`,
  `rename`, `mkdir`, `getattr`, `setattr`, `query`; and `.super`, `.device`
  and `.format` as they are read and written now.
- **Values stay the namespace's.** `fs.write(path, table)` is stored as bytes
  with a mark in front, and read back as the table: the server does that
  today (`TABLE_MARK`), and in the protocol it moves to the namespace, which
  already packs and unpacks for `/Temporary`. The server stores bytes.
- **Attributes are `sys.pack`'s bytes on the wire as on the disk**, since
  what a launcher says - a program's path, its arguments - is longer than
  `/Temporary`'s forty-eight characters. `getattr` answers the node's facts
  in fields - kind, size, the stamp, the date, its extents - and its stored
  attributes as those bytes, paged if they are long; `setattr` sends the
  changes the same way. The server has to read them to merge them and to
  answer a query, so it has a small reader and writer of that format for
  flat tables of names to strings, numbers and booleans - what attributes
  are - and refuses anything else.
- **A query scans what it is asked about**: the folder named and what is
  under it, each file's facts and attributes against the terms. No index,
  and so **no path put in the disk's spelling first** - which is the second
  walk of every request while an index exists, 38% of a random read
  (18.273). Whether that holds up is part 3b's to measure.
- **And what is around it now**: the stick's partition behind the USB driver
  (`blockproto.h`, in C), the block cache (`blockcache.lua`'s rules), the
  device's counters behind `.device`, a write's date from `/Devices/clock`,
  a blank disk formatting itself once, and a replay said out loud.
- **Held by what holds the disk now** - `arm-queries`, `arm-interchange`,
  `x86-disk`, `run_power`, the USB suites' `/Home`, Disk Benchmark's suite -
  unchanged, since they speak through the namespace; and a check of the
  wire itself: a request of every shape a hostile caller can send refused
  without the server's state changing.

**3b. Measured** - **done 29 September** (`testing.md` 18.283). Against
the Lua server on one disk: `getattr` 350 to 235 us, a 4 KB read 410 to 276,
`setattr` 1,912 to 548, random 4 KB reads 1,796 to 3,824 IOPS, sequential
437/202 to 514/301 MB/s. A query scans: by name over 2,000 files 6 ms, 200
answers 12 to 15 ms, one folder under a millisecond - once one scan answers
every page and attributes are read only when asked for, both done then. And
**a query of 200 answers had failed outright in Lua**, its one reply too big
for a message.

**3c. The namespace's side in C** - **not done, on 3b's numbers**: the
client's Lua is about 15 of a round trip's 203 us, about 1.9 KB of garbage a
request, and nothing on a frame's path reads the disk. The rest is the IPC
under QEMU. Revisited if a program on a deadline ever reads `/Home` in its
loop.

## What is Diego's to decide, if anything

Nothing yet: the direction was his ("yes, now"), and every step keeps the
format the disk already has, so a `/Home` made before is read after. One
question for step 3, **put to him on 29 September with 3b's numbers**
(`testing.md` 18.283): **whether a query scans the folder it is asked about,
or an index is kept. Diego: "scan"** - the same day, so the scan stays and
there is no index to build. Today the
index is built on the first query - every file's attributes, the whole disk
- and from then on every request is spelled the disk's way first, because
the index is keyed by path. The recommendation is the scan: queries come
from `find`, Tracker's search and the query suite, never from anything on a
frame's path, and dropping the index drops the second walk from every
request that is. 3a builds the scan, since it is the simpler of the two and
the one that can be measured; an index is added if the numbers ask for it.

## No limit (8 October 2026)

Diego, on being told `/Home` on the M700's stick was 512 MB and a file had
met kfs's twelve extents: "why there is a limit of 512mb?", "i dont want a
limit" - and, asked how the stick in the machine should get the whole of
itself, "Grow it in place".

The 512 MB was never kfs's: blocks are counted in 32 bits, sixteen
terabytes of them. It is `STICK_HOME_MB`, the size of the partition the Mac
builds as an image and the stick is written from byte for byte, chosen on
19 September as a floor. What kfs itself fixes is two things, and
both go:

- **G1, extents without a ceiling.** An inode has room for twelve and no
  more, and a file whose blocks are in more pieces than that is refused -
  `doom.elf`, 23 MB, on a partition with 261 MB free in pieces. When a file
  needs a thirteenth, its twelfth slot becomes a pointer, `count` 0 - which
  no extent ever has - and `start` a block of extents, 512 more; `extents`
  counts them all. A file with twelve or fewer is written exactly as
  before, so a disk with none is unchanged and still version 1.
- **G2, a filesystem that grows.** The superblock says where the bitmap and
  the inode table are and how large; neither is fixed in place. Growing to
  `n` blocks writes a bitmap for `n` blocks and an inode table of `n / 16`
  (the rule `mkfs` already uses) into the space being added - nowhere
  anything points yet - copies the old ones in, marks the old ones' blocks
  free, and then writes the superblock: one block, the one moment it is
  the new filesystem rather than the old. A power cut before that write is
  the old filesystem, whole; after it, the new.
- **G3, the partition grows.** The disk server, which alone may write the
  stick's partition (keyring K7), extends `/Home`'s entry in the GPT to
  the last usable block, primary and backup with their CRCs, then grows
  the filesystem into it - asked for once, by a person, never by itself.
- **G4, new sticks start whole.** `mkusb.sh` makes `/Home`'s partition
  fill the stick it writes and formats it there, writing only the blocks
  in use, so a 115 GB `/Home` takes about as long to write as 512 MB did.

Before the M700's stick is grown, its `/Home` is copied to the Mac.

**Changed the same hour**: "cant we just format the stick", "to the real
size", "and just have the entire stick". So G2 and G3 are not built. The
stick is written again with `/Home` filling it (G4), and what only the
M700's stick held is copied to the Mac first and put back. G1 stays,
because a file in pieces is a limit on any size of disk.
Then "we format the stick to a certain size and thats it", "we dont need to
dinamycally grow the fs", "8gb", and "we can do a 2gb stick now": `/Home`
is made at 2 GB when a stick is written (`STICK_HOME_MB`), sparse on the
Mac, and that is its size. G4's filling the whole stick is not built.

## Version 2: when a file was made (13 October 2026)

Diego, after Tracker's list view drew a Created column (`docs/tracker-list.html`):
"Do the created_at, modified_at change to the file system". Modified was
always there - the inode's `mtime`, a stamp of seconds and a count within
the second. Created was not, and the inode's 128 bytes were full: 32 of
facts and twelve 8-byte extents.

**What it costs nothing to keep it in**: the word at offset 4, which was a
link count - written as 1 for a file and 2 for a folder, and never read,
since kfs has no hard links. In **kfs version 2** that word is when the
node was made, in seconds since 1970 (`struct kfs_inode.created`), taken
from the stamp it was made at; a node made with no clock keeps 0. Writing a
file over keeps its Created and gives it a new Modified. 32 bits of seconds
last until 2106.

**Version 1 needs no rewriting**: anything below `KFS_CREATED_FIRST`, the
first second of 2000, is "not known" (`kfs_created`), and version 1's link
counts are 1 and 2. So a version 1 disk - every stick's `/Home` before this -
is read as it is, and `diskfs` makes it version 2 at mount, after the
journal, by its superblock's version word alone (`kfs_upgrade`): one block,
every other byte of which is rewritten the same, so a torn write leaves
either version and both are read. Files from before say they do not know
when they were made, and Tracker shows their Modified there in grey; every
file made after has its own.

**The protocol** carries it in `disk_node.created`, which was a reserved
word - the struct's size is the same, so an installed application built
before (`doom.elf` and the rest) reads it as the zero it always was.
`created` is what a node *is*, so a `setattr` of it is refused, and a query
can ask for it as for `modified`. A version 3 disk is refused, as an unknown
one always was.



## Writing at an offset (N14, decided 14 October 2026)

**Why**: `DISK_OP_WRITE` replaces a file whole, from a region, and that was
enough while every writer was a program holding the whole file. A copy
from another computer over SMB (`docs/sharing.md` N14) arrives a megabyte
at a time, at offsets, and a file can be larger than the memory there is.
Two ways were put to Diego: `smbd` collecting the pieces in memory and
writing once at close, which caps a copy at the memory to spare; or the
filesystem writing a range. Diego: "go with B" - the filesystem.

**What**: `DISK_OP_WRITE_AT` - `path`, `offset`, the bytes in the region (or
`u.data`), and whether to create the file when it is not there. The file
grows when the range ends past it; a gap between its end and `offset` reads
as zeroes.

**How it stays safe**: as a whole file is written today, **the new bytes go
to blocks nothing points at yet**, never through the journal. Every block
the range touches is written anew - its old bytes read, the new laid over -
and then **one journalled transaction** swaps those blocks into the file's
extents, grows its size and frees the old ones. A power cut before the
commit leaves the file exactly as it was; after it, the piece is there.
Nothing is ever half one and half the other, and no block a reader holds is
written over in place.

**What it costs**: a piece rewrites the blocks at its two ends (a block is
4 KB) and the file's extent list; a sequential copy writes each block once
and appends to the list, and coalescing keeps it short. Held on the Mac by
`tools/test_kfs.lua` - pieces in order and out of order, a gap, a power
cut between data and commit - against the same bytes written whole.

## Writing in place, and a gap of zeroes in runs (Linux L1b, 14 October 2026)

A sandbox's disk (`docs/linux.md`) is a file its guest writes over a block
at a time, for as long as it lives. `WRITE_AT` writes every range anew, to
blocks nothing points at yet - right for a file a person saves, because a
power cut leaves it whole one way or the other - and wrong for this: a disk
image written a 4 KB block at a time that way ends in a piece a write, and
`KFS_FILE_RUNS` is reached in an afternoon.

**`DISK_IN_PLACE`**, a flag on `WRITE_AT` (`kfs_write_in_place`,
`kfs_place_at`): the bytes laid over the blocks the file has, none taken,
its inode, extents, size and time untouched, refused past its end with
nothing written. **Not a transaction**: what a guest writes is the guest's
filesystem's to keep whole, with its own journal, as on any disk - which is
what a raw disk image on ext4 or APFS is given too. It is not told to a
folder's watchers, since nothing a folder lists has changed. And
**`DISK_OP_FLUSH`**: a stick asked to write out what it holds, for a guest
that flushes its disk.

**A gap written many blocks a call.** A file grown past its end has the gap
written as zeroes, and that was a block a call from `part` - a million calls
for a 4 GB disk. The disk server gives `kfs` a megabyte of zeroes
(`zeros`, `zero_blocks`), and a block wholly in the gap goes out in runs of
it. **Zeroes rather than blocks only reserved**, because a guest reads its
whole disk: blocks handed over unwritten would show it whatever the drive
held before. `fs.size(path, bytes, create)` sets a file's size - `WRITE_AT`
with nothing written and `DISK_CUT` - and `sandbox disk new` grows a disk a
256 MB piece at a time, so it is said as it goes.

Held by `tools/test_kfs.lua` (eight checks: only the file's own blocks
written, its extents and time as they were, the refusals, and a 2 MB gap in
517 calls without the buffer and far fewer with it - each with a control
that bites) and `arm-sandbox-linux` (`testing.md` 18.637).

## Grouped commits (15 November 2026)

**Decided by Diego on 15 November 2026**: "yes, build grouped commits in
diskfs". JetSki was slow on the M700, and the browser's telemetry found
the machine 98.7% idle and the stick busy: across one load of The Verge,
15,338 device writes, 89 MB, and 66.8 s of the 75 s spent writing
(`roadmap.md`, *JetSki's speed*). kfs journals metadata only, so file
data goes straight to blocks nothing points at yet. But every operation
was its own transaction, committed before it was answered: its blocks in
the journal, two journal headers, its blocks home, and the stick told to
write out what it holds each time. A cookie written, a cache entry
touched, a SQLite page: each paid that.

**An operation is now a step in an open group**, answered once its blocks
are held. The group is committed as one transaction on whichever comes
first:

- `DISK_OP_FLUSH`, which is `fsync`, so whatever asks for its writes to
  be on the disk still gets exactly that;
- half the journal held (`KFS_TXN_MAX / 2`, 127 blocks);
- 1000 ms after the group's first step, on the disk server's own clock.
  The receive waits until then, and a group is never held longer;
- **a whole file replaced** (`DISK_OP_WRITE`, Lua's `fs.write`), which is
  how a Kosmos program saves - a document, a setting, a picture - so a save
  is on the disk when it is answered.

**What is grouped is what ported code writes**: an offset at a time
(`WRITE_AT`), with creating, renaming and removing. POSIX's own rule
applies to it: kept when the program asks, by `fsync`. **And when a ported
program ends**: the POSIX layer notes each drive a program changed and
asks each for its writes once, at the end (`posix_changes_kept`) - a
POSIX `main` returning, and a Lua program ending in an image that carries
the layer, since SQLite and WebKit are reached from Lua. SQLite's commit
is deleting its journal, which it never asks to be kept: without the
second, `x86-sql`'s 5000 rows came back after a reboot as none, the
transaction rolled back from the journal that was still there. Never on
`close`, because WebKit's caches open, write and close a file at a time,
and committing on each close would bring back the cost grouping removed.

The first gate without those two found it: six suites stop QEMU the moment
their work is done, which is a power cut, and read the disk image
afterwards. A picture saved by `fs.write`, a model saved in Cafesa3D, an
ELF `tcc` wrote and SQLite's test output were all lost in that last
second. The disk was consistent, but the files were not there.

That is what every other system does with its page cache and a flush
every few seconds. What a power cut loses is at most that second, never
the filesystem: a group not committed leaves the disk as it was before
the group, and one committed is whole.

**A step that fails is undone alone** (`kfs_step`, `kfs_step_undo`). A
step marks where the group stood. Any block it overwrites that an
earlier step already held is copied first. On failure those blocks are
put back and the held count and the freed runs are cut back to the
marks. So one refused write never takes its neighbours' writes with it.
A step too big for what is left of the journal (`KFS_E_TOO_BIG`) is
undone, the group is committed, and the step is tried again alone.

**Reads see the group**, because `kfs_read_block` answers from the held
blocks before the disk.

**What a step frees waits for the commit, unless the group made it.** A
freed block stays marked used in the held bitmap, because an undo may
put back the file that pointed at it. But a block the group itself
allocated, freed by an earlier step, was never in the last commit, and
no undo reaches back past the current step. So `kfs_step` gives those
back as it begins. It reads the bitmap as the last commit left it, from
the disk underneath the held copy, and clears in the held copy each
freed block that is clear there.

Without that, a file rewritten in place inside a group could never reuse
the hole its last rewrite left, since every rewrite is copy-on-write.
SQLite's database ended in 1317 extents where it had 26, and speedtest1
ran five times slower (`testing.md` 18.836).

**A ported program's write inside a file goes over its blocks**
(`DISK_OVER`, `kfs_overwrite`; Diego, 15 November 2026). The release above
was half of it. SQLite rewrites 1 KB pages inside 4 KB blocks, and a block
rewritten in a group could not go back to where it was, since its old
copy was held until the commit. So the POSIX layer's `write` asks for the
bytes to be laid over the file where it already is, when they lie inside
it, and the file's time set in the group. Past the end, or with
`DISK_CUT`, the write is copy-on-write as any other. Every write a Kosmos
program makes stays copy-on-write: only ported code, whose databases keep
journals of their own, is written over.

What it gives up: a crash can tear a block such a write was laying down.
SQLite's journal is for exactly that, and it is safe here because
SQLite's `fsync` of its journal commits the group, so the journal is on
the disk before the database is written over.

Held by `tools/test_kfs.lua`, on the host:
- two operations grouped take two journal-header writes, against twelve
  alone;
- the files are there after the commit and after a mount;
- a step that rewrote the root directory held by an earlier step is
  undone, the earlier step kept;
- a removal undone, and the free blocks counted;
- a power cut mid-group;
- a step too big, refused, committed and retried;
- a file rewritten and appended to over 200 steps of one group ends in no
  more pieces than the same writes committed one by one.

Its control, without the undo copy, fails five of these. On the guest,
`x86-disk` writes forty small files at an offset, as ported code writes: 81 device writes grouped, against
286 when the control commits every operation. After two seconds and a
reboot, all forty are there, committed by the clock alone.

## Found without a boot word (10 December 2026)

Diego: "also find /Home automatically, no boot words at all", "so we have
1 generic image that works in t14, m700, macpro, etc". Until now `/Home`
was the kernel's disk unless `opt/kosmos/home` named a partition by its
GUID (or `usb`, the first Kosmos partition on a stick), and each machine's
netboot line carried its own GUID.

With no word, `diskfs` now looks for it:

1. **The kernel's own disk**, when it is blank (it is formatted, as
   before) or holds a Kosmos filesystem with a `Home` folder at its top.
   That is QEMU's disk and a memdisk. A disk with anything else on it - the
   T14's NVMe, with Windows - is passed over and left alone.
2. **Otherwise a partition on a SATA disk, then on a USB stick**, that
   holds a Kosmos filesystem whose top folder is `Home`, whatever the
   partition's type: the M700's partition 4 is one Windows made, a basic
   data partition. A partition of Kosmos's own type that is blank counts
   too, as a new stick's does. Each one is tried by mounting it and
   looking for the folder; one that is not it is put back untouched.

`/Sandboxes` and `/Models` are found the same way by their own folders,
from partitions only, and never formatted unasked. The word still wins
when it is given, for the suites and for a machine with two homes.

**The wait, measured against what it costs.** The first build of this,
the same day, waited for a stick on every machine whose kernel disk was
not a home: `diskfs` gave a USB stick twenty seconds to appear, as it
did when `opt/kosmos/home=usb` said one would. A machine with no disk at
all, which is most of the suites' machines and an M700 with its stick
out, then booted twenty seconds late, and `x86-core` and `x86-storage`
ran past their time. It was set aside rather than committed.

So without a word there is no wait. The USB driver brings up every port
before it answers anyone (`xhci_server`'s `bring_up`), TEST UNIT READY and
its retries included, so by the time `diskfs`'s first question is
answered every stick that was in at boot is a unit or has failed. A home
stick is in at boot. `diskfs` therefore looks once. The twenty seconds
stay for a boot word that names a stick, which says one is coming.

The disks are searched once, at the first request, and the answer kept.
The first build searched again on every request when nothing was found,
which is every request on a machine with no disk: each one asked the USB
and SATA drivers for their partitions. The display suites, which boot
without a disk, stopped drawing within 20 seconds, and `x86-display-2`
passed again once the search was kept. A stick put in after boot is not
taken as `/Home` without a word; with `opt/kosmos/home=usb` it still is.

## Locks (29 December 2026, 0.12.509)

`DISK_OP_LOCK` locks a range of a file's bytes for the process that asks:
shared, exclusive, or released, with the meaning POSIX gives `fcntl`'s
record locks. A process that asks for a range it already holds changes it,
and one lock may be split in two. Another process in the way is answered
`DISK_ERR_LOCKED`, with the lock and its holder. Nothing waits in the
server: `F_SETLKW` asks again every hundredth of a second from the
process's own side.

`user/servers/filelock.c` holds the list and knows nothing of the disk, so
`tools/test_filelock.c` runs it on the Mac. A lock is kept by the file's
inode and the process's number, in memory. It ends in one of four ways:

- the process releases it, or closes any descriptor of the file, which is
  POSIX's rule;
- the process ends. Nothing watches for that: when a lock is in somebody's
  way, `diskfs` asks Nebula whether its holder is still running
  (`ended.h`), and drops all its locks when it is not. A process's number
  is never used twice in one boot;
- the file is deleted;
- the machine restarts.

Locks bind only programs that ask for them. A program that reads or writes
without asking is not stopped. `/Temporary`, sticks and network places keep
none, and `fcntl` says ENOTSUP there.
