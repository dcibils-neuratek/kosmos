# Drives, a disk utility

*`roadmap.md` 6h. The window is `drivesapp.html`, agreed by Diego on 6
December 2026 ("mockup is perfect"); the diagram is
`drivesapp-architecture.png`, from `drivesapp-architecture.html`. Its five
questions answered as recommended the same day - "as recommended, and hfs+
reading first" - so the HFS+ reader (`hfsplus.md`) comes before D1.*

Diego, 6 December 2026: "the drives app should be able to show as much info
as possible from the hardware device, partitions, filesystems, and be able
to create, modify, erase and format partitions", and "then we can keep
adding drivers to handle filesystem formats".

The Drives window built on 19 September (6e) shows the drives, a bar of
partitions and a row each. Since 0.12.282 it also has a Details card, and
the drive server names sixteen formats it does not read (6g). This is the
next window: the guidelines' browser shape, every fact the machine has, and
the commands that change a drive.

## What a person can do

1. **See every drive** in the sidebar: the machine's own first, then what is
   plugged in, each with its connection, size and what it mostly holds.
2. **See a drive's hardware**: vendor and model as the drive says them, how
   it is connected (SATA, or USB with its port and ids), its capacity in
   bytes and sectors, its partition table, and the space no partition
   holds.
3. **See its partitions to scale**, in a map where no partition is thinner
   than its name, coloured by family - Mac, Windows, Linux, FAT, Kosmos -
   and as rows: number, name, format, type in the table, size, used, and
   whether Kosmos reads it.
4. **See everything about one partition**: where it starts and ends, its
   size, its type by name and number, whether it is aligned; its format,
   which kind of that format, version, block size, label, identity; and
   what opening it would do, or why it does not open.
5. **Open a partition in Tracker**, **copy the details** as text, **eject**
   a drive.
6. **Format a partition**: a name and a format, with what will be lost said
   in words before a red button naming the partition.
7. **Make a partition** in free space, its size dragged or typed.
8. **Resize** a partition (Q4), **rename** it, **delete** it.
9. **Erase a whole drive**: a new table, GPT or MBR, and one partition
   across it, formatted; the drive's name typed when any partition on it is
   one Kosmos cannot read.
10. **Never touch what Kosmos stands on**: the machine's own disk (Q3) and
    every partition a Kosmos server holds - `/Home`, `/Sandboxes`, `/Models`
    - grey every command that changes a drive, with the reason.

Formats offered, in the order they can be written (Q2): exFAT, FAT32 and
kfs; then NTFS and ext4; HFS+ and APFS last. A format with no writer yet is
listed greyed with what it waits for. Until formatting is built the menu leaves
out every command that changes a drive (0.12.451).

## The architecture

### At a glance

```
 Drives (app, Lua) ---------------- drivelist.lua (the model, one copy)
     |                                   |
     |  reading                          +-- /Drives        drives.c: volumes, formats named (6g)
     |                                   +-- /Devices/blocks, /Devices/disks: each drive's size and names
     |                                   +-- /Devices/usb   which port and ids a stick is on
     |
     |  changing: one sheet, one request
     +-- /Devices/partition  -> partd (C)
                                  Partition Kit (GPT and MBR, read and written)
                                  fat_format + fat_write (FAT12/16/32), exfat_format
                                  kfs_mkfs (kfs.c)
                                  |
                                  the drivers' layout endpoint (new), given to partd alone
                        ahci.c, the USB driver (xhci.c)
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The window: sidebar, map, rows, facts, sheets | the UI kit, `ui.lua`; the HIG's browser shape | the window is new; any widget it needs goes into the kit |
| Every fact, as rows | `drivelist.details`, `drivelist.part_type` | **built** (0.12.282) |
| What a partition holds | `/Drives`, `drives.c` with `drives_probe` | **built** (6g) |
| A drive's size, vendor, model | `blockproto.h`'s INFO, through `blocks.lua` | as it is |
| A stick's port, ids, speed | `/Devices/usb`, as `lsusb` reads it, matched by unit | **grows**: the USB driver says which unit is which port |
| Free space found, partitions placed, both GPT copies, CRCs, the protective MBR; MBR tables | the **Partition Kit**, `user/kits/partition/`, the installer's (`installer.md`) | **new kit**, shared with the installer; MBR writing added for Drives |
| Writing a table, formatting, refusing what Kosmos stands on | **`partd`**, the installer's server, speaking `partproto.h` | **new server**, shared; Drives adds format, delete, resize and erase ops |
| FAT made and written | `fat_format`, `fat_write.c` (`drivewrite.md`, `installer.md`) | **new**, shared |
| exFAT made | `exfat_format`, beside `exfat_decode.c` | **new** |
| kfs made | `kfs_mkfs` in `kfs.c`, as `mkfs` uses it | as it is |
| Blocks outside a mounted partition | the drivers' **layout endpoint**, beside read and write | **new**, the installer's |
| Who may change a drive | init's grant `kosmos: needs partition`, only for a file the image serves | **new**, the installer's |
| Telling Tracker and the sidebar | the drive server scans again after `partd` says it changed a drive | **grows**: one pulse |

**Nothing here is a second copy.** The installer designed `partd`, the
Partition Kit and the layout endpoint for the same work, and Drives is
their second user. The FAT writer is `drivewrite.md`'s. The format
readers that come after (6i) are servers of their own, NTFS's way, and the
Drives window learns of each by its name in `/Drives` and nothing else.

### What crosses, and how

- **Reading** is what it is now: `fs.volumes`, `blocks.info`, a few hundred
  bytes per drive, asked when the window opens and when a drive comes or
  goes - never on a repaint.
- **A change** is one request to `partd` - a declared shape, `partproto.h`:
  the drive's unit, the operation, the partition, the new size or format
  and name - and one reply. `partd` holds the reply while it writes and
  answers when it is done, so the window draws the sheet's progress from
  what it has and never waits in a repaint (`design.md` §2).
- **Formatting a big partition** writes little: exFAT's boot region, its
  bitmap and root - a few megabytes on 466 GB; FAT32's two FATs, about
  3.6 MB a copy on a 466 GB volume of 32 KB clusters. Blocks go through
  the layout endpoint's region, never as message payloads.

### C and Lua

`partd`, the Partition Kit and every formatter are C: they are loops over
sectors, and a mistake there loses a drive. The window and `drivelist` are
Lua: they decide what to show and ask.

### The busiest path

There is none at a frame's rate. The slowest thing is erasing and
formatting a drive, bounded by the writes above - under a second on a USB 3
stick. The window's own cost is drawing a map and some rows.

## Steps

1. **D1 - the window, reading**: the browser window as drawn, every fact,
   the commands drawn and greyed. A suite holding the facts on the
   `x86-fsprobe` sticks.
2. **D2 - the Partition Kit and `partd`**, from `installer.md`: read and
   write GPT and MBR, on a stick only; New Partition and Delete.
3. **D3 - Format**: FAT32 and kfs, then exFAT.
4. **D4 - Erase Drive and New Partition Table.**
5. **D5 - Resize** (Q4), for the formats Kosmos writes.

## Diego's questions - answered 6 December, as recommended

- **Q1. Changes at once, or queued?** Each sheet acts when its button is
  pressed (recommended), or GParted's way, a list and one Apply.
- **Q2. Which formats first?** exFAT, FAT32, kfs (recommended), then NTFS
  and ext4, HFS+ and APFS last.
- **Q3. The machine's own disk.** Read only in this window (recommended
  until the installer needs it), or the Windows partitions changeable and
  never Kosmos's.
- **Q4. Resize.** Grow and shrink what Kosmos writes; only grow the end of
  the rest (recommended). A partition's start never moves.
- **Q5. Readers after this.** HFS+, ext4, APFS, then as asked
  (recommended).
