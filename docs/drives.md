# Drives: other machines' filesystems

`/Drives` is every volume on every drive that is not the one Kosmos started
from, named and read: one drive server in C (`user/servers/drives.c`) owning
the whole prefix, speaking `drivesproto.h`. How it came to be - the units,
the partition tables, FAT and exFAT, the Drives app - is `usb.md` §8, step
6, written as it was built; `drives.html` is how it looks, and
`drivewrite.md` how writing to a stick is designed. This document is what
the drive server reads with, and starts with the one filesystem it does not
read itself.

| Filesystem | Read by | Since |
|---|---|---|
| FAT16, FAT32 | `fat_decode.c`, inside the drive server | 6a-6b, 16 September |
| exFAT | `exfat_decode.c`, inside the drive server | 6f, 28 November |
| NTFS | `libntfs-3g`, in the NTFS server, `ntfs.elf` | 28 November |
| BitLocker | nothing: listed, never opened | 28 November |
| kfs | listed, not opened (`usb.md` 6b) | 16 September |

---

## NTFS

**NTFS sticks are read at `/Drives`, read only, by `libntfs-3g`** - the
library every Linux reads NTFS with - vendored untouched in
`runtime/upstream/ntfs-3g/` (the 2022.10.3 release, `README.kosmos.md`
there) and running in a server of its own. Agreed in `roadmap.md` on 15
November, over a reader of Kosmos's own: Microsoft publishes no
specification, and runs, attribute lists, B+ tree indexes, compression,
sparse files and the fix-ups on every MFT record are each a place a new
reader is quietly wrong for a year.

### The pieces

```
  a program        fs.list("/Drives/TRAVEL/Italy")
      |
  drive server     drives.c: finds the volume, sees "NTFS    " at byte 3,
      |            relays the request with the rest of the path
  NTFS server      ntfs.c (Kosmos's side): a mount per volume, the
      |            /Drives answer composed from the library's
  the seam         kosmos_volume.h: plain C, no POSIX and no ntfs-3g types
      |
  libntfs-3g       kosmos_volume.c (ported code's side): the library's
      |            device table over a kntfs_source; mounted read only
  USB driver       blockproto.h READ, into the server's own region
```

- **`user/servers/ntfs.c`** is Kosmos code: it includes `ntfsproto.h`,
  `drivesproto.h` and `kosmos_volume.h`, and neither POSIX's headers nor
  the library's - the line `CLAUDE.md` draws, "never included by Kosmos's
  own kits, servers and applications". It keeps up to four volumes open,
  least recent out, and answers `NTFS_OP_FACTS` (label, size, free) and
  `/Drives`'s own GETATTR, LIST and READ.
- **`runtime/ports/ntfs-3g/kosmos_volume.c`** is ported code, built against
  `runtime/posix/` with the library: it supplies the one thing the library
  asks of a platform, a `struct ntfs_device_operations`, over a
  `kntfs_source` - a function that reads sectors - and turns the library's
  inodes and attributes into `kntfs_entry` rows and bytes.
- **`ntfs.elf`** is all of that and the library, linked as an image of its
  own (30 MB, most of it the library and the POSIX layer), a `system`
  package in `/Home/System/NTFS`: the system's image does not carry it, as
  it does not carry the LLM's, and a machine without it still lists an NTFS
  volume - as NTFS, not readable.

### How the drive server finds it

**A call blocks until it is answered**, and `kosmos_call` has no timeout,
so the drive server must never call an endpoint nobody serves. So it is not
handed the NTFS server's endpoint at birth. Init starts the NTFS server
after `/Home` can be read (it loads `ntfs.elf` from there), and only then
sends the drive server `DRIVES_OP_ATTACH`, the endpoint travelling with the
message. The drive server takes that from one process alone - its parent,
read from the process table when it starts (`SYS_SENDER` names the sender)
- so no program can stand in for the NTFS server. It then scans again, and
the NTFS volumes already listed are opened. If the NTFS server dies, the
next relay fails, the drive server drops it and says so, and the volumes
are listed and unreadable again.

### What is relayed, and what is not

The drive server keeps everything that is about the drive: which unit and
partition, the volume's name among the others (`PHOTOS 2`), its id - the
64-bit serial at 0x48, `ntfs:` and sixteen hex digits - and what each
program has read (`.device`, `.programs`). What is about the filesystem goes
to the NTFS server: `struct ntfs_request` is the drive server's request with
the volume's unit, first sector and length in front of it, the path cut to
what is inside the volume, and a READ's region granted with it. The reply
comes back as it was.

### The device, and the blocks it keeps

`libntfs-3g` reads a volume in two ways: **its own structures in small
pieces, over and over** - a 1 KB MFT record, a 4 KB index block, each time a
path is walked - and **a file's data in whole runs**. The first time this
was written it kept one transfer of a megabyte, and the walk of the suite's
volume took 288 transfers, because the MFT and the indexes and the files
are far apart and each displaced the other. So:

- a read smaller than 64 KB, or not on a sector, is answered from **32
  blocks of 64 KB**, least recent out - 2 MB a volume. The MFT's records
  sit together and an index's blocks near each other, so a path's walk is a
  handful of transfers;
- a read of 64 KB or more that begins on a sector goes **straight into the
  caller's buffer**, in transfers of up to a megabyte. A film is not copied
  twice and does not push the MFT out of the blocks.

Blocks of 64 KB rather than a megabyte because a cold read of metadata is
what a person waits on: 64 KB from a USB 2 stick is about two milliseconds,
a megabyte thirty. **The whole of the suite's volume, every file read, is
thirteen transfers now.**

### Names

- **As the volume spells them, and found as Windows finds them.** The
  library has one switch for both: told to ignore case it matches
  `Hello.TXT` to `hello.txt`, and lowers every name it lists. So the
  volume is left case-sensitive, and made blind to case only while a path
  is looked up; one request at a time reaches it, so nothing sees the
  switch half way.
- **No short names.** Windows keeps an 8.3 name beside a long one -
  `HOLIDA~1.TXT` beside `Holiday photos.txt` - as a second entry in the
  directory for the same file. A listing leaves it out; asked for by name,
  it reaches the file.
- **NTFS's own files are not the person's**: `$MFT`, `$Bitmap` and the rest
  of the first sixteen records are left out of the volume's top, as are
  `.` and `..`.
- **UTF-16 on the volume, UTF-8 at `/Drives`**, both ways. A name longer
  than a `/Drives` entry's 63 bytes is listed cut at a character's edge,
  and the cut name does not open - the entry's size, which every
  filesystem behind `/Drives` shares, is the limit, not NTFS's.

### BitLocker

BitLocker writes `-FVE-FS-` where NTFS writes its name, over ciphertext. The
volume is listed - a drive with a partition missing looks broken - as
`Untitled`, filesystem BitLocker, not readable, and never opened. Unlocking
one is not planned.

### How it is tested

- **On the Mac, `tools/test_ntfs.py`** (in `make host-check`), 65 checks:
  `libntfs-3g` built for this Mac makes a stick (`mkntfs`, then
  `tools/ntfsput.c` fills it - Homebrew's ntfs-3g needs macFUSE, which needs
  a password) with a resident file, paths two down, a 4 MB film, a file in
  two runs, a sparse file, forty names in a directory of index blocks, a
  name in Chinese and German, and a long name with a short one beside it;
  `tools/ntfsls.c` reads it through `kosmos_volume.c`, the NTFS server's own
  half, and every file's bytes, every name and the transfer count are held
  to what was put there - and the free space to **macOS's own NTFS**, which
  reads without a password (`hdiutil attach -readonly`): somebody else's
  reading of the same volume. Controls: names lowered (the case switch
  left on) fails 45 checks; short names listed fails one; the blocks not
  kept fails the transfer count (339).
- **On the machine, `tools/run_ntfs.py`** (`x86-ntfs`), 21 checks: the same
  stick on xHCI, `ntfs.elf` on `/Home`, and a program asking `/Drives` - the
  label, NTFS, the free space macOS counts, the serial, the top's nine
  names, a path in capitals, the short name, the film whole and into a
  region, the sparse file's zeros, forty names paged twelve at a time,
  BitLocker listed and refused. Its control is a second boot with no
  `ntfs.elf`: the volume listed as NTFS and unreadable, nothing dead.
- **It found a bug that was not NTFS's**: `/Drives`'s client in init never
  said where a listing's next page starts, so every page after the first was
  asked for at offset 0 and a directory of more than twelve names never
  finished listing. No FAT or exFAT stick in a suite had one.

### Internal disks

**A computer's own disk is read as a stick is, and every partition on it
is listed, named for what it is** (29 November 2026; every partition since
6 December - the M700, whose Windows is beside Kosmos's `/Home` and
`/Sandboxes` on one SATA disk). The drive server is given `/Devices/disks` -
the SATA driver's read endpoint, in the same `blockproto.h` shape as
`/Devices/blocks` - beside the sticks', and walks both: the sticks first, so
a stick keeps the name it had, then the disks.

- **Which volume is on which**: `/Devices/disks`' units start at 0 as the
  sticks' do, so a volume on a disk carries the SATA driver's unit with
  `DRIVES_UNIT_DISK` (bit 31) set (`drivesproto.h`). The NTFS server is
  handed the disks' endpoint fourth and told a volume's unit the same way
  (`ntfsproto.h`); each server opens a region with each driver, since a
  driver copies into the region it was handed.
- **Every partition, and what it is to Kosmos** (Diego on the M700, 6
  December 2026: "the drives app still dont recognize my kfs partition").
  Until then only what Windows would give a letter was listed - GPT's basic
  data type, or an MBR type of NTFS, exFAT or FAT - and kfs was dropped as
  the machine's, so 65 GB of Kosmos's own read "Not read". Now each volume
  carries a `role` in its declared shape (`DRIVES_ROLE_*`, in the 32 bits
  that were `reserved`, so the record stays 256 bytes):
  the EFI system partition is the firmware's, and the rest of what
  `drives_part_is_data` says no to - Microsoft's reserved, Windows'
  recovery - the machine's; `/Home`, `/Sandboxes` and `/Models` by the
  boot words that name them; a partition a disk server guards that no word
  names; and a kfs partition nothing serves. The Drives window names each -
  EFI system partition, Microsoft reserved, Windows, Kosmos Home, Kosmos
  Sandboxes, Kosmos disk (`drivelist.title`) - and Tracker's sidebar leaves
  the machine's and Kosmos's own out (`drivelist.in_places`).
- **Which partition is `/Home` comes from the boot words**, read by the
  drive server with `kosmos_boot_option` - the same `opt/kosmos/home` and
  `opt/kosmos/sandboxes` each disk server reads to choose what it serves,
  so the two agree by construction, before the disk server has started as
  after. Asking the disk servers was the other way, and it would mean
  handing the drive server an endpoint to `/Home` - the authority to read
  every file there - for a fact the machine was started with. The guard
  below says the same thing once a disk server runs, and is what makes it
  true whatever this code believes.
- **A kfs partition is never served here.** Its contents are `diskfs`'s,
  and a second reader beside its writer would read a volume changing under
  it; so every kfs volume, and every one with a disk server's role, is
  listed unreadable, a listing of it under `/Drives` is refused, and Open in
  the Drives window goes to `/Home` or `/Sandboxes`, where it already is. A
  kfs partition nothing serves is listed and not opened, for now.
- **Home's facts are its disk server's**: the drive server cannot read a
  sector of it, so the window asks `/Home/.super` - the superblock, read by
  the one process that has the partition open - for its block size, its
  blocks and how many are free (`drivelist.held_facts`).
- **What Kosmos keeps is refused underneath as well**: the SATA driver
  refuses a read of any range a disk server guarded, `/Home`'s and
  `/Sandboxes`', to every holder of `/Devices/disks` - so they would not be
  readable here whatever the type said.
- **Read only**, as a stick is: the drive server holds no write endpoint,
  and the NTFS volume is mounted `NTFS_MNT_RDONLY`.
- **Tested** by `x86-ntfs`'s second boot, the suite's NTFS volume behind
  q35's AHCI; by `x86-satadrives`, a disk laid out as the M700's - EFI,
  reserved, Windows, Kosmos Home and Sandboxes by Diego's own GUIDs - whose
  five partitions the window names, whose Home opens at `/Home` with its
  facts, and whose Home the drive server refuses to list while it lists the
  EFI partition (the control); and on the host by
  `tools/test_drivesdecode.c`, which holds `drives_part_is_data` and
  `drives_part_role` to the M700's kinds of partition.

### Not done

- **Writing**, which `drivewrite.md` designs for FAT and exFAT and leaves
  NTFS out of: the volume is mounted `NTFS_MNT_RDONLY` and the device
  refuses every write with `EROFS`.
- **Names past 63 bytes**, above: a `/Drives` entry's size, for every
  filesystem.
- **Not yet tried**: compressed files, EFS-encrypted ones, and reparse
  points - OneDrive's placeholders, junctions. The library reads the first
  and refuses the second; what `/Drives` makes of each is untested, and a
  stick from Windows with them on it is the test to add.

## What a drive holds (6 December 2026)

`/Drives` reads FAT16, FAT32, exFAT and NTFS, and lists kfs and BitLocker
without opening them. **Sixteen more formats are named** by `drives_probe`
in `drives_decode.c`, each from the signature its own document puts at a
fixed byte - HFS+, HFS, APFS, ext2, ext3, ext4, XFS, Btrfs, ReFS, F2FS,
ISO 9660, UDF, LUKS, Linux swap, JFS and FAT12 - with the label, kind,
block size and UUID its superblock keeps. They are listed and not opened:
a drive from a Mac or a Linux machine says what it holds, and the Drives
window says "Kosmos recognises HFS+ and does not read it yet". A reader for
each comes as a server of its own, NTFS's way (`roadmap.md` 6i).

Every volume carries where it is as well: its first sector, its size, the
table it was found in and its type there, which `drivelist.part_type`
names. The record is `struct drives_volume` in `drivesproto.h`, 256 bytes,
four to a page; `fs.volumes` reads every page.

**Not done**: an MBR's extended partition is listed as one volume and not
followed into its logical partitions; a GPT partition's own name is not
kept; HFS+'s and APFS's labels live in their catalogs and wait for their
readers; and the Drives window drawn in `drivesapp.html` - agreed on 6
December - is the next step (`roadmap.md` 6h).

