# Writing to a stick

*Daily driver 8, piece 2 (`roadmap.md`, *A daily driver*). Designed on 28
November 2026, agreed on 6 December, and built: the writers and the drive server
in 0.12.450 (`testing.md` 18.1350), Eject and the windows in 0.12.451 (18.1351).
The window is
`drivewrite.html`; the diagram `drivewrite-architecture.png`, from
`drivewrite-architecture.html`.*

Until 0.12.450 `/Drives` read FAT16, FAT32 and exFAT (USB 6a-6f) and wrote
nothing: init handed the drive server the USB driver's *read* endpoint and
never the write one. Diego's (8), 28 November:
"USB drives - exFAT, writing, NTFS read". This is the writing.

## What a person can do

1. **Copy files onto a stick** - dragged in Tracker, pasted, or saved there
   from any application's Save window - and folders, whole.
2. **Make a folder, rename, and delete** on a stick, in Tracker, as in
   `/Home`.
3. **Eject** - a button beside each stick in Tracker's sidebar, in the
   Drives window, and in a right click on the stick. Eject finishes every
   write, marks the volume clean and says **"TRAVEL can be removed"**; a
   stick with a write still going says how much is left and finishes first.
4. **Know when a stick was pulled out without Eject**: the next time it is
   plugged in, a notice says so, once, and the stick opens as it is.
5. **See how full it is**, as now - and the number changes as files go on.

NTFS stays read only (`roadmap.md`, *NTFS*). A Kosmos volume on a stick is
`/Home`'s, written by the disk server, as now.

**Where the windows differ from the drawing.** The progress at the foot says
"9 of 14 files" and how much of the whole is copied, as every copy in Tracker
does, with Stop beside it. A drag between a stick and anywhere else copies. A
stick's file dropped on the Trash is asked about, as Delete does. Drives keeps
an ejected stick in its list until it is pulled out, and says "Ejected: it can be
taken out". Its commands that change a partition are left out of the menu until
they are built (`drivesapp.md` D2 to D5). An Open or Save window lists sticks
and has no Eject.

## The decisions - agreed

**Agreed 6 December 2026, all three as recommended** (Diego: "all as recommended"): D1 A, D2 A, D3 A.

**D1. Who may write a stick.** Today every program is handed `/Drives` to
read.

- **A. Every program that has `/Drives` may write it**, as every program
  may write `/Home`. A Save window is the application's own, so an
  application saving to a stick is the application writing. *Recommended*:
  a stick is a person's files in the same way `/Home` is, and the
  consent step Kosmos lacks (`roadmap.md`, per-launcher permissions) is
  where narrowing it belongs - for `/Home` and `/Drives` together.
- B. Only programs that declare `kosmos: needs drives` - Tracker, and any
  application whose Save window should reach a stick. Narrower, and every
  application with a Save window would have to ask.

**D2. What deleting on a stick does.**

- **A. It asks, then deletes**: "Delete IMG_2213.JPG from TRAVEL? It does
  not go to the Trash." A stick is often carried to another machine, where
  a Kosmos Trash on it would be a folder of nonsense. *Recommended*.
- B. Into a hidden `.Trashes` folder on the stick, as the Mac does - and
  emptied with the Trash.

**D3. A stick pulled out while writing.**

- **A. Said, and opened as it is**: FAT and exFAT keep a "volume dirty"
  mark, set at the first write and cleared at Eject; a stick plugged in
  with it set gets the notice of (4). Nothing is repaired - the order of
  writes (below) means what may be lost is the file that was being
  written, never another one. *Recommended*.
- B. As A, and opened read only until a repair Kosmos does not have yet.

## Architecture

```
 Tracker, a Save window           user/bin/apps/tracker.lua, user/lib/openfile.lua
        |  fs.write / fs.mkdir / fs.rename / fs.remove   (the namespace, as for /Home)
        v
 /Drives  -  drives.c, C            WRITE, MKDIR, RENAME, REMOVE, EJECT: new ops
        |                           in drivesproto.h, declared shapes
        |  fat_write.c / exfat_write.c - pure, beside the readers, tested on the Mac
        v
 USB driver's WRITE endpoint        blockproto.h WRITE and FLUSH, which init now
                                    hands the drive server too
```

**What supplies each piece**, and what is new:

| Piece | Supplied by | New? |
|---|---|---|
| The calls a program makes | the namespace's `fs.write`, `fs.mkdir`, `fs.rename`, `fs.remove`, `fs.write_from` | no: what `/Home` takes |
| The wire | `drivesproto.h` | five operations: WRITE, MKDIR, RENAME, REMOVE, EJECT |
| Where free clusters are, a chain grown, a directory entry made | `fat_write.c` and `exfat_write.c`, pure, beside `fat_decode.c` and `exfat_decode.c` | **new**, and the one door to writing either format - the next user is Drives' Format... (`roadmap.md`) |
| Blocks to the stick | the USB driver's write endpoint, `BLOCK_OP_WRITE` and `FLUSH` | no: the disk server already writes a stick's Kosmos partition through it |
| What may not be written | the USB driver's guard: the blocks of the partition that is `/Home` (`BLOCK_ERR_GUARDED`) | no: it holds for the drive server as it does for anyone |
| Eject in the windows | Tracker's sidebar, the Drives window, the right click | **new** button and menu item, in the kit's look |
| The notice | the notifications server (`/Running/notify`) | no |

**Data and control.** A file's bytes travel in a region, as a read's do
(`DRIVES_REGION`): `fs.write_from` hands the region and the message says
where and how much. A small write - a kilobyte - may ride in the message,
as a read's reply does.

**C and Lua.** All of it that touches a byte is C, in the drive server and
the two pure writers. Tracker's and the Drives window's buttons are Lua.

**The order of a write**, which is what makes a pull safe for every other
file. For a new file: the data clusters first; then the table, both
copies, linking them; then the directory entry naming it, last - so a
stick pulled before the end has clusters marked used that no entry names
(space lost until a repair), and never an entry pointing at nothing. For
exFAT, the allocation bitmap goes with the table. FAT32's free-cluster
hint (FSInfo) is written at Eject, as a hint is allowed to be stale.

**The busiest path**: copying a 4 GB film onto a stick. The bytes go from
the program's region to the drive server's in one `fs.write_from` per
megabyte, and from there to the stick in transfers of a megabyte
(`BLOCK_TRANSFER_MOST`); the table is written once per megabyte, not once
per cluster. What decides the time is the stick: a USB 2 stick writes at
10 to 30 MB a second, so 2 to 7 minutes, and the window says so as it goes.

**Tests**, one per piece as it lands: the writers on the Mac, writing into
volumes `mformat` and `hdiutil` made, then read back by **the Mac's own
FAT and exFAT** (mounted with `hdiutil`, and `fsck_msdos` / `fsck_exfat`
asked whether the volume is consistent) - somebody else's reading of what
Kosmos wrote. Then a guest suite: a file written through `/Drives`, the
machine stopped, the image read on the Mac.
