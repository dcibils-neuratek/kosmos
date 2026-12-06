# HFS+ read at /Drives

*`roadmap.md` 6i, first of the readers, before 6h's window. Diego, 6
December 2026: "as recommended, and hfs+ reading first". No window of its
own: a drive from a Mac opens in Tracker like a FAT stick does.*

The M700's USB drive is HFS+, journalled, in an MBR partition of type 0xAF.
Since 0.12.282 the drive server names it and shows its label and block size;
this makes its files readable.

## What a person can do

1. **Open a Mac drive** in Tracker and the Open window, at `/Drives/<label>`,
   and every program can read it as it reads a FAT stick: list, look at a
   file's size and dates, read it, play it, copy it to `/Home`.
2. **Names as the Mac shows them**: Unicode, found whatever their case on
   an ordinary HFS+ volume and exactly on a case-sensitive one (HFSX).
3. **Large files and fragmented ones**: a film of several gigabytes, and a
   file in more than eight pieces.
4. **See how full it is**, in Drives and Tracker, from the volume's own count.
5. **Be told** when a file cannot be read and why - a file macOS compressed,
   a drive that was not ejected cleanly - in Drives' Details and Info.

Read only, as FAT, exFAT and NTFS are. Writing is `drivewrite.md`'s, later.

## The architecture

```
  a program        fs.list("/Drives/Untitled/Movies")
      |
  drive server     drives.c: the volume found (6g's probe says HFS+), the
      |            path walked through the catalog, the bytes read from
      |            the file's extents
  hfsplus_decode   pure C: the volume header, a B-tree node, a catalog
      |            record, an extent record, a name compared - no I/O
  USB driver /     blockproto.h READ into the drive server's region, as
  AHCI             every volume is read
```

| Piece | Supplied by | New? |
|---|---|---|
| The volume found, its label, block size | `drives_probe` (6g) | built |
| The volume header, the HFS wrapper an old Mac put round it | `hfsplus_decode.c` | **new** |
| A B-tree node: its descriptor, its records, a key | `hfsplus_decode.c` | **new** |
| The catalog: a folder's records, a file's record, its forks | `hfsplus_decode.c` | **new** |
| The extents overflow file, for a file in more than eight pieces | `hfsplus_decode.c` | **new** |
| Names: UTF-16 on the volume, UTF-8 at `/Drives`, folded for lookup | `hfsplus_decode.c` | **new** |
| Walking a path, listing, reading, the blocks kept | `drives.c`, beside its FAT and exFAT paths | **grows** |
| The `/Drives` protocol | `drivesproto.h` | as it is |

**Why in the drive server, and Kosmos's own.** Apple published the format
whole (TN1150, "HFS Plus Volume Format"), and Linux's `fs/hfsplus` is a
second description to check it against. A read-only reader is a volume
header, a B-tree walk and extent lists - FAT's size, not NTFS's - so it is
decoded where FAT and exFAT are, with the same pure-decoder split and host
test, and needs no image of its own.

**Looking a name up without Apple's ordering table.** The catalog is sorted
by parent folder and then name, and HFS+ orders names by its own case
folding (`FastUnicodeCompare`, a table of about 3,000 entries). A reader
only has to find a folder's records: it descends the index by the parent's
number alone - which is the key's first half, plain integers - to the
folder's thread record, then walks the leaves until the parent changes,
matching the name as it goes. So no table is needed to read, only a fold
that says when two names are the same: exact on HFSX, and on HFS+ the
simple case folding of Unicode's `CaseFolding.txt` (common and simple
lines), which agrees with Apple's for every letter a person types.

**Names out.** HFS+ stores names decomposed (é as e and a combining
accent). They go out as UTF-8 recomposed, so Tracker draws é and a name
typed with é finds the file. A name that a recomposed form changes is
still found by its stored form.

**What is left out, and said.** Files macOS compressed (`decmpfs`, mostly
the system's own files, rarely a person's) are listed with their size and
read as unreadable, with the reason. Hard links and folder hard links (Time
Machine) are followed in a step of their own (H4). The journal is not
replayed: a volume not cleanly unmounted is read as it is on the disk, and
Details says "not ejected cleanly; some recent changes may be missing".

### What crosses, and how

Nothing new crosses a process boundary. Blocks come into the drive
server's region as every volume's do; a request and its reply are
`drivesproto.h`'s. A catalog node is 4 or 8 KB and a path's walk is a few
of them, kept in the drive server's blocks as FAT's sectors are.

### C and Lua

C: it is a loop over bytes in a server other programs wait on.

### The busiest path

A film played from the drive: one catalog walk when it opens, then reads
of the file's extents straight into the caller's region - the same path a
FAT file's clusters take, with fewer, longer runs.

## Steps

1. **H1 - the decoder** (built, 0.12.284): the volume header and wrapper, nodes, catalog and
   extent records, names and the fold; `tools/test_hfsplusdecode.c` held to
   volumes this Mac's `hdiutil` makes, HFS+ and HFSX, checked file by file.
2. **H2 - `/Drives`** (built, 0.12.284): GETATTR, LIST and READ in `drives.c`; free space;
   `x86-hfsplus` boots a stick with a Mac-made volume and reads every file
   back, byte for byte, with a fragmented file and a name in each case.
3. **H3 - the M700's drive**, by Telnet: listed, a song played from it.
4. **H4 - hard links**, and folder hard links.
5. **H5 - compressed files** (`decmpfs`, zlib and LZVN), if a drive of
   Diego's asks.
