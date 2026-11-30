<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# The installer: Kosmos onto a machine's own disk

Diego, 29 November 2026: "we neee to create an installer for kosmos so it
can be installed on a hard drive". Written the same day, before any of it is
built, for him to agree to. It is `roadmap.md`'s *An installer: Kosmos onto a
machine's own disk*, and the daily-driver list's item (7), "booting from its
own disk with two slots". The windows are `docs/installer.html`; the diagram
is `docs/installer-architecture.png`, drawn from
`docs/installer-architecture.html`.

**In short.** Installer is an application, started from a Kosmos stick. It
lays a GPT out on a disk the person chooses: an EFI system partition of
Kosmos's own holding the loader and two system slots, and `/Home` in a
partition of Kosmos's type. It copies the system and its packages there,
writes the first person's choices, and asks the firmware to start Kosmos from
that disk. Three new pieces do the sector work, all in C: the **Partition
Kit** (one GPT reader and writer, which today exists three times), the
**FAT writer** that `drivewrite.md` already designed, and **`partd`**, a
server that is the only process allowed to change a partition table or
Kosmos's boot partition. Everything else is already there: the SATA driver,
`diskfs` started a fourth time on the new partition, `files.copy` through
regions, `prefs.lua`, the package manifests. The loader learns the slots and
how to write its own boot entry, because Nebula never calls the firmware's
runtime services and should not start.

**What is out of reach, said first.** Kosmos reads NTFS and does not write
it, so the installer cannot shrink Windows. It installs on a whole disk, on
free space Windows' own Disk Management has made, or on an empty partition
Windows made, which is how the M700 got its `/Home` on 15 November. An NVMe
disk cannot be a target yet (*NVMe*, below), which leaves the T14 out until
NVMe is a driver process.

---

## Feature set

### Starting it

- **From a Kosmos stick**, as *Install Kosmos* on the desktop and in the
  launcher pad. It is an application in the image, so every Kosmos boot has
  it, and the desktop shows the icon only on a boot from a stick (D11).
- **At the prompt as `sysinstall`**, for the suites and for a machine
  reached by Telnet. The program and the window share one library, as `pkg`
  and Packages do.

### Choosing where

- **Every disk the machine has, listed with what is on it**: its model and
  size, each partition's name, size, filesystem and label, and how full a
  volume Kosmos can read is. FAT, exFAT and NTFS show their labels and use
  (`/Drives` reads them); BitLocker is named as BitLocker; a Kosmos `/Home`
  is named as such, with its size used.
- **The disk Kosmos is running from is listed and cannot be chosen**, with
  the reason beside it.
- **Three ways to use a disk**, offered only where they fit:
  - **Erase the whole disk** and give it all to Kosmos.
  - **Use free space**: an unpartitioned stretch of at least 8 GB, such as
    the one Windows' *Shrink Volume* leaves. Everything else on the disk is
    kept.
  - **Use a partition**: one that holds nothing Kosmos recognises, or an
    old Kosmos `/Home`. The M700's partition 4 is this case.
- **A bar of the disk**, before and after, so the person sees which piece
  changes.
- **How much goes to `/Home`**, all of the space chosen by default. A
  separate drive for sandboxes is offered, off by default (D6).

### Being told what will happen

- **One page that says what is erased, in plain words**: "Everything on
  Samsung SSD 860, 256 GB, will be erased: Windows (NTFS, 173 GB, 96 GB
  used) and 3 other partitions." Or, beside Windows: "Nothing on this disk
  is erased. Kosmos takes the 64 GB of free space after Windows."
- **The name of the disk typed or confirmed** for *Erase the whole disk*:
  the Install button stays off until the person ticks a box that names the
  disk and its size.
- **What changes in the firmware**: that Kosmos will start first, and that
  Windows stays in the firmware's boot menu (D3). A machine with BitLocker
  is told to have its recovery key at hand.

### The first person's choices

- **The password** for the login (`docs/login.md`), typed twice, with
  *Set it later* beside it. Where it is sealed is D1.
- **The look**: the fourteen looks of Appearance, Starlight first, shown as
  swatches. The live desktop wears the one chosen, so the person sees it.
- **The network**: automatic, or a fixed address (address, netmask,
  gateway, name server), as the Network window keeps them. Only the wired
  card: Kosmos has no Wi-Fi driver.
- **The time zone**, as Preferences' Date and Time offers it: an offset
  from UTC.
- **Files from this stick**: the stick's `/Home` folders listed with their
  sizes, none ticked by default. Passwords are left on the stick unless
  ticked (D7).

### Installing

- **Progress in steps the person can read**: the table written, the boot
  partition made, the system copied, the packages copied, the files copied,
  everything checked, the firmware told. Each shows its size and time.
- **Every file checked after it is written**: read back from the disk and
  held to its SHA-256 from the package's manifest, or to the source's for a
  person's file.
- **Cancel until the table is written**, and a plain account afterwards of
  what is on the disk if it stops later (*A power cut*).
- **A log**, `/Home/System/install.txt` on the new disk, and the same on
  the stick.

### Afterwards

- **Restart**, with the sentence that matters: "Take the stick out when the
  screen goes dark." The first boot from the disk shows the login's lock if
  a password was set.
- **Updating later uses the same slots**: a new system is written beside the
  one running and kept only if it starts (*Two slots*). That is item (7)'s
  second half and has its own step.

---

## How a PC boots Kosmos today, read from the code

- **The loader is `boot/efi/loader.c`**, about 50 KB built. It opens the
  filesystem of the device it was loaded from (`LoadedImage->DeviceHandle`,
  then `SimpleFileSystem`) and reads fixed paths there:
  `\boot\kosmos.bin`, `\boot\kosmos.sums` and `\boot\kosmos.cmdline`. Over
  the network it fetches the same names by TFTP.
- **`kosmos.bin` is the whole system**: the kernel with the userland image
  inside it, 42 to 46 MB in today's builds (`build/x86_64/kosmos.bin`,
  `build/netboot/boot/kosmos.bin`).
- **The stick** (`tools/mkusb_image.py`): a protective MBR, a GPT at both
  ends, an ESP of 192 MB with 1 KB clusters (FAT32 needs 65,525 clusters at
  least), and `/Home` in a second partition of Kosmos's type
  `8A9DC8A8-83CF-4F7F-962B-43157A68F14A`. That partition's own GUID goes on
  the command line as `opt/kosmos/home=`.
- **`diskfs` finds `/Home` by that GUID**, on a stick or a SATA disk, even
  when its type is Windows' basic data. It never formats a partition on a
  SATA disk unasked: `mkfs --yes` does, through `/Home/.format`.
- **Nothing in Kosmos calls the firmware after ExitBootServices.** The
  loader keeps the system table's `runtime_services` field only as part of
  the struct, and nothing in `kernel/`, `hal/` or `arch/` uses runtime
  services. There is no `SetVariable` and no NVRAM write anywhere.
- **AArch64 has no UEFI path at all**: QEMU `virt` loads `kosmos.elf` and
  jumps (`boot.md`, first section).

### What the disks allow

- **The SATA driver** (`user/drivers/storage/ahci.c`) serves blocks in
  `blockproto.h`'s shape on two endpoints: `/Devices/disks`, which reads and
  which every program has, and a write endpoint only the disk servers have.
  **A write lands only inside a range a disk server guarded**, which is the
  partition it serves. So today no process can write a partition table on a
  SATA disk, or any block outside a mounted Kosmos partition. That is the
  rule the installer has to change, carefully.
- **The USB driver** has the same two endpoints for sticks.
- **NVMe is inside Nebula** (`hal/pc/nvme.c`, chosen by `hal/pc/blk_bind.c`
  after the loader's memdisk). It is the kernel's one disk, which `diskfs`
  reads whole from sector 0 as a kfs volume, with no partition table. It is
  not on the block protocol, so `/Drives` cannot list it and no partition
  on it can be named. `roadmap.md` already wants "NVMe as a userland driver".
- **GPT is read in three places**: `drives_decode.c` (`gpt_partitions`,
  `gpt_entry_array`, used by `drives.c` and `diskfs.c`), the USB driver's
  `storage_decode.c` (`gpt_header_at`), and `user/lib/gpt.lua` (`disks`,
  `sticks`). It is written in two more, on the Mac: `mkusb_image.py` and
  `run_sata_home.py`. Nothing on Kosmos writes one.
- **FAT is read** by `fat_decode.c` in the drive server, and written by
  nothing; `drivewrite.md` designs `fat_write.c` and is waiting for Diego.

---

## The layout on the disk

On a disk Kosmos is given whole:

| # | partition | type | size | holds |
|---|---|---|---|---|
| 1 | `KOSMOS BOOT` | EFI system | 512 MB (D5) | the loader, two system slots, the command line |
| 2 | `KOSMOS HOME` | Kosmos `8A9DC8A8-...` | the rest | `/Home`: `/Home/System`, the person's files, `/Keyring` |

Beside Windows, the same two partitions go into the free space (or the
second goes into the partition chosen), and Windows' entries are kept byte
for byte, in their places in the table.

Partitions start on a 1 MiB boundary, as Windows and Linux place them, which
suits 512-byte, 512e and 4Kn disks alike.

**The boot partition**, FAT32 with 4 KB clusters (512 MB is 131,072 of them):

```
\EFI\Kosmos\BOOTX64.EFI      the loader, the boot entry's file
\EFI\BOOT\BOOTX64.EFI        the same loader, the fallback path, on a disk
                             whose only ESP is Kosmos's
\boot\kosmos.cmdline         opt/kosmos/home=<the new partition's GUID>
\boot\slots                  which slot boots, and the tries left (below)
\boot\a\kosmos.bin           a system, with
\boot\a\kosmos.sums          its page sums, as the loader checks them now
\boot\a\package.txt          its manifest: version, protocols, SHA-256s
\boot\b\...                  the other slot, empty after an install
\EFI\Kosmos\register         present until the boot entry is written
```

Kosmos's ESP is a partition of its own, also beside Windows (D2). Windows'
ESP is usually 100 to 260 MB and already holds its boot manager, so two
46 MB slots would not reliably fit there. Keeping them apart also means a
Windows update never touches Kosmos's files and Kosmos never writes
Windows'. The UEFI specification allows more than one ESP on a disk; the
firmware finds each, and the boot entry names the partition by its GUID.

**The command line on the disk is new and short.** The stick's words
(`opt/kosmos/telnetd`, `opt/kosmos/vnc=control` and the rest) are a
development stick's and do not travel. The installed disk gets the `/Home`
word and nothing else.

---

## Two slots

Item (7) asked for a system that can be updated and fall back, and the
layout is where that is decided.

**`\boot\slots`** is one 512-byte record the loader reads and writes:

```
"KOSSLOTS"   8   magic
version      4   1
good         1   'a' or 'b': the slot that last came up
trying       1   'a', 'b', or 0: a slot to try once
tries        1   how many starts the trying slot has left, 1 when set
reserved   ...   zeros
crc          4   CRC-32 of what is above
```

- **The loader** reads the record. If `trying` is set and `tries` is above
  0, it lowers `tries`, writes the record back through the firmware's own
  FAT driver (`EFI_FILE_PROTOCOL.Write` and `Flush`, which every UEFI
  firmware has), and boots the trying slot. Otherwise it boots `good`. It
  tells the kernel which with `kosmos-boot/slot=a` beside the words it adds
  now.
- **Kosmos marks a slot good** once the desktop has come up: init asks
  `partd` (`PART_OP_SLOT_GOOD`), which sets `good` to the running slot and
  clears `trying`. A system that panics, hangs or never reaches the desktop
  is never marked, and the next start boots `good` again. That rule needs
  no clock and no counter beyond one try.
- **An update** is a new system package (*The system as a package*)
  written into the slot that is not `good`, its sums checked, then
  `trying` set. Nothing the running system boots from is touched until the
  new one has proved itself.
- **A damaged record**, a bad CRC, boots slot `a` and says so on the screen.
  A slot whose sums fail is refused as `kosmos.bin` is refused now, and the
  loader falls back to the other slot.

An install writes slot `a` and sets `good = a`. Slot `b` is empty until the
first update.

---

## How it boots afterwards

**Nebula does not reach the firmware, so the loader writes the boot
entry.** Runtime services are callable before ExitBootServices, while the
loader is still a firmware application, and that is the only time Kosmos
code runs in that world. Calling them from Kosmos after boot would mean
mapping the firmware's runtime regions into some process and calling
firmware code from it, with the firmware's own bugs around
`SetVirtualAddressMap`; for one variable written once per install that is
the wrong place to pay.

So:

1. The installer leaves `\EFI\Kosmos\register` on the new ESP.
2. **The loader, on any boot**, looks for that file on every FAT volume the
   firmware can see (`LocateHandleBuffer` for `SimpleFileSystem`). The
   stick's loader finds it on the next restart; the disk's own loader finds
   it if the person starts the disk from the firmware's boot menu.
3. It builds the entry: an `EFI_LOAD_OPTION` named "Kosmos", whose device
   path is the volume's own (`HD(partition, GPT, its GUID, start, size)`)
   with `\EFI\Kosmos\BOOTX64.EFI` after it. It writes `Boot####` with the
   first free number, puts it first in `BootOrder` (D3), and removes the
   file.
4. The stick's loader then says "Kosmos is installed on this computer's
   disk. Take the stick out; it will start again in 5 seconds", and calls
   `ResetSystem`. Started from the disk, the loader just boots.

**On every boot from the disk**, the loader checks that its entry is still
first and puts it back if a Windows update moved Windows' boot manager ahead
of it (D3). Windows does that after feature updates on many machines.

**The fallback path** `\EFI\BOOT\BOOTX64.EFI` is written too. On a disk with
no other system, most firmware boots it with no entry at all. Beside Windows the fallback
path is never reached, because Windows' entry comes first, which is why the
entry matters. Whether the ThinkCentre and the ThinkPad add an entry for a
fallback path by themselves, as much firmware does, is not known yet.

**What is not known yet**, and the first boot on each machine will say:

- **The Mac Pro 2013.** Apple's firmware lists the fallback path in its
  Option-key picker. Whether it honours `Boot####` and `BootOrder` as a
  default, or only its own startup-disk setting, is uncertain; if it does
  not, the Mac Pro starts Kosmos from the picker until that is solved.
- **BitLocker.** On some machines with a TPM, a changed boot order makes
  Windows ask for its recovery key once. The confirm page says so.
- **Secure Boot** must be off, as it is for the stick now: the loader is not
  signed.

---

## The system as a package

The installer needs the system's files: the loader, `kosmos.bin` and its
sums. The stick's ESP holds them, but `/Drives` lists every volume except
the drive Kosmos started from, and the ESP is no business of every program.

**So the system becomes a package**, `kosmos`, of a new kind `boot`, with a
manifest like every other (`docs/packages.md`):

```
name        kosmos
title       Kosmos
kind        boot
version     0.12.155
protocols   7f3c9a1e0b2d4c58
into        boot slot
file        BOOTX64.EFI      50865  ...
file        kosmos.bin    46187800  ...
file        kosmos.sums      90240  ...
```

- **The stick's build puts it in `/Home/System/Boot/`**, as it puts JetSki
  in `/Home/System/Apps`: `tools/installed.py` lists it, and
  `tools/packages.py` writes its manifest. The stick carries `kosmos.bin`
  twice, 46 MB on a 2 GB `/Home`.
- **A netbooted machine gets it from the package server** through
  `systemapps`, as it gets JetSki. That makes the M700, booted over the
  network with `/Home` already on its SATA disk, able to install a boot
  partition beside the `/Home` it has.
- **The installer refuses a package that is not the running build's**
  (`protocols` against `sys.protostamp`, the version against
  `kosmos-boot/build=`), with a sentence.
- **An update is the same package from the server**, written into the
  other slot. One shape for installing and updating, and `pkg` lists the
  system beside the applications.

---

## The architecture

### At a glance

```
 Installer (app, Lua)  /  sysinstall (program, Lua)
        |   sysinstall.lua - the sequence, one copy for both
        |
        +-- /Devices/disks, /Drives          what is on each disk (read, as now)
        +-- /Devices/partition  -> partd     the table, the boot partition, the slots
        +-- /Services MOUNT     -> init      diskfs on the new /Home, as /Install
        +-- files.copy                       /Home/System and files, through regions
        +-- prefs.under("/Install")          the look, the network, the clock
        +-- the login's lock code (D1)       the password, sealed
                    |
 partd (C)  Partition Kit + FAT writer + FAT reader + Crypto Kit's SHA-256
        |   blockproto.h on the drivers' new layout endpoint
 ahci.c (C), the USB driver (C), later an NVMe driver
```

### Every piece, and what supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The windows, the disk bar, the swatches | the UI kit, `ui.lua` | as it is |
| The sequence: plan, confirm, write, copy, check, register | **`sysinstall.lua`**, a library the app and the program share | **new** |
| Which disks there are, their units, sizes and names | `/Devices/disks` and `/Devices/blocks`, `blocks.lua` | as it is |
| Each partition: name, type, GUID, size | the **Partition Kit**'s reader, through `gpt.lua` | **new kit**, replacing three readers |
| What a volume holds: filesystem, label, used | `/Drives` (`drives.c`, `ntfs.c`) | as it is, plus its partition's GUID in a listing |
| The new table: free space found, partitions placed, CRCs, both copies, the protective MBR | the **Partition Kit**, `user/kits/partition/`, pure C | **new kit**; Drives' *Format...* and a disk utility would use it |
| Writing the table and the boot partition, refusing anything else | **`partd`**, `user/servers/partd.c`, speaking `partproto.h` | **new server** |
| A FAT32 volume made, and files written on it | `fat_write.c` from `drivewrite.md`, plus `fat_format` | **new**, shared with writing to sticks |
| Reading the boot partition back | `fat_decode.c` | as it is |
| Blocks to the disk outside a mounted partition | the drivers' **layout endpoint**, a third endpoint beside read and write, given to `partd` alone | **new**, in `ahci.c` and the USB driver |
| The new `/Home` formatted and filled | `diskfs` a fourth time, started by init on the new partition's GUID and mounted for the asker at `/Install`; `kfs_mkfs` behind `.format` | **new role** for the same server, and `SERVICE_OP_MOUNT` |
| Copying files | `files.copy`, `read_into` and `write_from_at` through one region | as it is |
| Each file's sum | the Crypto Kit's SHA-256 | as it is |
| The system's files | the `kosmos` package in `/Home/System/Boot`, `packages.lua`'s manifest reader | **new package kind**, `boot` |
| The look, the network, the time zone | `prefs.lua`, given a root: `prefs.under("/Install/Home")` | **grows**: one function |
| The password | the login's lock-file code (`login.md` L2), sealing an empty keyring for the new disk | depends on L2 (D1) |
| The slots and the boot entry | the loader, `boot/efi/loader.c` | **grows** |
| A slot marked good | `partd`, asked by init once the desktop is up | **new op** |
| Who may do any of it | init's `SPAWN_GRANTED`: a new word `kosmos: needs partition`, given only to a file the image serves (`keyring_grant`'s rule) | **new grant** |

**Nothing here is a second copy.** The installer writes no filesystem code: kfs
is `diskfs`'s, FAT is the FAT writer's, the table is the Partition Kit's. It
writes no preferences format: `prefs.lua` writes the files. It writes no
package format: the manifest is `packages.lua`'s. The only knowledge it has
of its own is the order the steps go in.

### partd

**One process may change how a disk is laid out, and it is a server in C.**
A partition table and a boot partition are written a few times in a
machine's life, and a mistake there loses everything on the disk. So the
authority is narrow and the code that holds it is small.

It is handed the drivers' layout endpoints and the console. Nobody is
handed `partd` but programs from the image that declare
`kosmos: needs partition`: Installer and `sysinstall` now, Drives' Format
later if Diego agrees (D10).

`partproto.h`, a declared shape:

```c
#define PART_OP_READ       1u  /* a unit's table, and its fingerprint */
#define PART_OP_PLAN       2u  /* a new table, checked and not written */
#define PART_OP_WRITE      3u  /* the plan written, if the fingerprint still holds */
#define PART_OP_FORMAT_ESP 4u  /* a FAT32 volume on a partition this plan made */
#define PART_OP_PUT_SLOT   5u  /* a boot package into a slot, from a path */
#define PART_OP_CMDLINE    6u  /* \boot\kosmos.cmdline, from declared words */
#define PART_OP_REGISTER   7u  /* \EFI\Kosmos\register left for the loader */
#define PART_OP_SLOT_GOOD  8u  /* init's: the running slot came up */
#define PART_OP_SLOTS      9u  /* what \boot\slots says, for Software Update */

struct part_request {          /* fixed size */
    uint32_t op;
    uint32_t unit;             /* the driver's unit, as blocks.lua names it */
    uint32_t driver;           /* SATA, USB */
    uint32_t count;            /* entries in the plan */
    uint64_t blocks;           /* the disk's size as the person saw it */
    uint8_t  fingerprint[32];  /* SHA-256 of both headers and the entries, as read */
    struct part_entry entries[8];  /* type, own GUID, first, last, name */
};
```

What it refuses, whoever asks:

- **a disk whose fingerprint changed** since it was read: the person
  confirmed one table and another is there;
- **a disk with a guarded range on it**, which is a disk a disk server is
  serving: the stick Kosmos runs from, or a disk whose `/Home` is mounted;
- **a plan that moves, resizes or retypes a partition it keeps**: a kept
  entry is kept byte for byte, at its index;
- **a plan whose new partitions overlap a kept one**, run past the last
  usable block, or are not 1 MiB aligned;
- **FORMAT_ESP and PUT_SLOT on a partition it did not create in this
  session**, or on an ESP whose volume label is not `KOSMOS BOOT` and whose
  `\boot\slots` is missing: it never formats or writes Windows' ESP;
- **a slot package whose files do not hold to their SHA-256**, before a
  byte reaches the ESP.

**The GUIDs it makes** (the disk's, the partitions') come from
`SYS_ENTROPY`, the source the Crypto Kit is seeded from.

### The layout endpoint

The drivers keep their rule that a write lands only inside a guarded range,
on the write endpoint the disk servers hold. **The layout endpoint has the
opposite rule**: a write anywhere on a unit **except** inside a range
another endpoint guarded. Same protocol, same `struct block_request`, one
new error, `BLOCK_ERR_IN_USE`. Only init makes it, and only `partd` is given
it. A bug in `partd` can still hurt the disk being installed on; it cannot
reach a partition that is mounted, and it cannot reach the disk at all unless
the installer asked for that unit.

### What crosses in a region, and what in a message

- **Messages**: every request to `partd` (a plan is under a kilobyte), the
  block requests to the drivers, `/Services`' MOUNT, the progress the app
  shows.
- **Regions**: every file's bytes. `files.copy` moves a file a region at a
  time from the stick's `diskfs` to `/Install`'s; `partd` reads the slot's
  files from `/Home/System/Boot` into its own region and writes them to the
  ESP through the driver's region, up to `BLOCK_TRANSFER_MOST` (1 MB) a
  transfer. No byte of a file becomes a Lua string.

### What is C and what is Lua

- **C**: the Partition Kit, the FAT writer, `partd`, the drivers' layout
  endpoint, the loader's slots and boot entry, and `diskfs` as it is. Every
  one of those is a loop over bytes or sits at a boundary where the caller
  may be wrong.
- **Lua**: the Installer window, `sysinstall.lua` and `sysinstall`. They
  decide and show, a few hundred calls in an install. Their cost is not on
  any path a person waits on.

### The busiest path: copying the system and the packages

The steps, and where the time goes:

1. **The table and the boot partition**: a few hundred blocks for the GPT,
   a FAT32 format (two tables of about 512 KB each at 512 MB), then the
   slot's 46 MB. Seconds.
2. **`/Home/System`**: JetSki (208 MB), WebKit, NTFS (30 MB), the LLM's and
   the rest, several hundred megabytes in all, to be measured on a real
   stick in I9.
3. **Each file read back and hashed**: SHA-256 in C at a few hundred
   megabytes a second, over the SATA disk's reads.
4. **A person's files**, when ticked: as large as they are.

**The stick decides it.** The M700 reads a stick at 32 to 65 MB a second
(`testing.md` 18.371); its SATA disk takes a write in 0.6 ms (18.836), and
kfs writes a file's data once, outside the journal (`design.md` 8.3b). So
roughly half a gigabyte of system and packages is 10 to 20 seconds of
reading, and the check after costs less than that again. The expectation is
an install under a minute before a person's files, and I9 measures it.

---

## Safety

**A disk the person did not choose is never written.** The chain that holds
that, from the top:

1. The installer names a unit only after the person chose it on a page that
   showed its model, size and partitions.
2. `partd` takes a fingerprint of what the person saw, and a table that
   changed since is refused.
3. The layout endpoint refuses any block inside a mounted partition, so the
   stick Kosmos runs from and its `/Home` are out of reach whatever
   `partd` does.
4. Kept partitions are compared before and after: the installer reads the
   table back and holds every kept entry to what it was. The suite also
   hashes every byte outside the new partitions, as `run_sata_home.py` does
   today.

**The order of writes**, so that a power cut leaves Windows starting and,
at worst, a half-made Kosmos nobody boots:

1. The table: the backup entries and header at the end first, then the
   primary entries and header. The primary is what everybody reads first,
   and it changes last.
2. The boot partition formatted, the slot written and checked, the command
   line written. Not yet bootable: `\boot\slots` is written last.
3. `/Home` formatted and filled, every file checked.
4. `\boot\slots`, then `\EFI\Kosmos\register`. Only now can the firmware be
   told about Kosmos.

A cut before step 4 leaves a disk with two partitions Kosmos made and no
boot entry. The installer, started again, finds them by their names and
types and offers to carry on or to start over.

**Beside Windows**, in plain terms:

- Kosmos cannot shrink NTFS. Writing NTFS is a decision for later
  (`roadmap.md`, *NTFS*), and resizing it safely is harder still. The
  installer says where to make room: Windows' Disk Management, *Shrink
  Volume*, then come back.
- An empty partition Windows made with *Do not format this volume* is
  offered as *Use a partition*, as `diskfs` accepts one today. Its type
  stays Windows' basic data unless D8 says to retype it.
- Kosmos does not write Windows' ESP, its boot manager or any NTFS byte.
- A BitLocker volume is named and left alone.

---

## NVMe

**An NVMe disk cannot be a target yet, and the reason is structural.** The
NVMe driver is in Nebula and gives the system one disk, used whole from
sector 0 by `diskfs`. There is no partition table on that path, no
`/Devices/disks` listing of it, and no way to guard a range. Installing a
GPT on it would leave a disk the running system could not then use.

The way through is the one `roadmap.md` already names: **NVMe as a driver
process speaking `blockproto.h`**, as `ahci.c` does for SATA, with the same
read, write and layout endpoints. Then `/Drives` reads the T14's Windows
NVMe as it reads the M700's SATA disk, `diskfs` finds `/Home` on it by
GUID, and the installer offers it. It is step I12 below, and the T14 waits
for it.

## AArch64 and the Pi 5

- **The layout is the same on every architecture**: GPT, a FAT32 ESP, kfs
  `/Home`. The Partition Kit, the FAT writer, `partd` and `sysinstall.lua`
  carry over unchanged.
- **The loader does not.** `boot/efi/` is x86-64: a PE32+ for x86, a
  Multiboot 2 information structure, a 32-bit trampoline. An AArch64 Kosmos
  started by UEFI needs a `BOOTAA64.EFI` of its own, and AArch64 has no UEFI
  path today, only QEMU's `-kernel`.
- **The Pi 5 is not UEFI by default.** Its EEPROM boot loader reads
  `config.txt` and a kernel from a FAT partition. So the Pi 5's install is
  the same disk layout with the board's own boot files in the boot
  partition, and the slots would be chosen through `config.txt`'s
  `tryboot` mechanism, which is the Pi's own A/B scheme. That is a
  `hal/pi5/` and a boot step for when the board is here, and nothing in
  this design blocks it.

---

## Steps

Each step is small, leaves the machine working, and adds a permanent test.
Everything runs under QEMU: q35 with its AHCI controller and an emulated
SATA disk, OVMF with a copy of its variables file so a boot entry survives
from one boot to the next, as `run_uefi.py` and `run_sata_home.py` set up
today.

- **I1. The Partition Kit.** `user/kits/partition/`, pure C: read and check
  a GPT (both headers, both entry arrays, CRCs, the protective MBR); find
  free space; place new partitions at 1 MiB; write a plan out as bytes,
  keeping every kept entry byte for byte. `drives_decode.c`'s and
  `storage_decode.c`'s GPT reading move into it; `gpt.lua` becomes its Lua
  face. *Test*: `tools/test_partition.c` on the Mac writes tables into
  image files and has **macOS read them** (`hdiutil attach -nomount` and
  `diskutil list`, no password for an image), against a table the Mac's
  own `diskutil` made. Controls: a CRC changed by one bit is refused; a
  plan overlapping a kept partition is refused. `disks` and the
  `x86-satahome` suite still pass on the moved reader.
- **I2. The FAT writer and a format.** `fat_write.c` as `drivewrite.md`
  has it, plus `fat_format` for FAT32 at a given size and cluster size.
  *Test*: on the Mac, volumes made and written, then checked by
  `fsck_msdos` and read by mtools' `mdir` and `mcopy`; the loader's own
  files copied in and their sums compared. If `drivewrite.md` is not
  agreed by then, this step builds the pure writer alone, and the drive
  server's use of it waits.
- **I3. The layout endpoint.** A third endpoint in `ahci.c` and the USB
  driver: writes anywhere but inside another endpoint's guard,
  `BLOCK_ERR_IN_USE`. init makes it and gives it to nothing yet but a test
  role. *Test*, `x86-layout`: the `run_sata_home.py` disk with `/Home`
  mounted on its second partition; a write to block 1 succeeds, a write
  inside `/Home` is refused, and every byte outside the blocks written is
  unchanged.
- **I4. `partd`.** `partproto.h`, READ, PLAN, WRITE, FORMAT_ESP, PUT_SLOT,
  CMDLINE, REGISTER; `kosmos: needs partition` in `SPAWN_GRANTED`. *Test*,
  `x86-partd`: a disk laid out like the M700's (an ESP, Microsoft reserved,
  NTFS with bytes of its own, free space at the end) gets Kosmos's two
  partitions in the free space; the image is read on the Mac by `diskutil`
  and mtools; Windows' partitions hash the same; a changed fingerprint, a
  plan that touches a kept entry, and a FORMAT_ESP on Windows' ESP are each
  refused. Control: the fingerprint check removed lets a stale plan
  through, and the suite fails.
- **I5. The system as a package.** `tools/packages.py` makes `kosmos`,
  kind `boot`; `tools/installed.py` puts it in a stick's
  `/Home/System/Boot`; `systemapps` brings it on a netboot. *Test*: on the
  Mac, the manifest's sums against the build's files; in the guest
  (`x86-usb`), the package's version and protocols match
  `kosmos-boot/build=` and `sys.protostamp`.
- **I6. The loader's slots and boot entry.** `\boot\slots` read, a try
  counted down and written back, `kosmos-boot/slot=`, the fallback to the
  good slot on bad sums; `\EFI\Kosmos\register` found on any FAT volume,
  `Boot####` and `BootOrder` written, `ResetSystem`; its entry put back
  first on a boot from the disk; `kosmos-boot/from=disk` when the device is
  not removable. *Test*, under OVMF with a persistent variables file: a
  disk with slot `a` good and `b` trying, where `b`'s sums are wrong, boots
  `a`; a disk with a register file and a fake "Windows Boot Manager" entry
  first (a tiny EFI program that prints a word and stops) boots Kosmos from
  the disk on the next start, with Windows' entry kept second.
- **I7. A slot marked good.** init sends `PART_OP_SLOT_GOOD` once the
  window manager says the desktop is up. *Test*: a boot of slot `b` with
  `trying = b` leaves `good = b`; a `b` that never reaches the desktop (a
  boot word that stops init before the window manager) boots `a` on the
  next start.
- **I8. The target drive.** `SERVICE_OP_MOUNT` on `/Services`: init starts
  `diskfs` on a partition named by GUID, a fourth role, and hands the
  endpoint to the caller, who mounts it at `/Install`. *Test*: a
  partition made by `partd` mounted, formatted through `/Install/.format`,
  a file written, read back after a reboot through `opt/kosmos/home`.
- **I9. `sysinstall`, end to end.** `sysinstall.lua` and the program. The
  main suite, `x86-install`: OVMF, a stick image as today's, an empty
  SATA disk; `sysinstall --disk 0 --whole --yes`; the next start without
  the stick boots from the disk alone, reaches the desktop, lists JetSki
  in `/Kosmos/Apps`, wears the look chosen, and has the network address
  set. A second run of it on the M700-like disk installs beside the fake
  Windows, which still hashes the same. The copy's time is printed and
  written into this document.
- **I10. The Installer window.** As `installer.html` draws it, a thin
  layer over `sysinstall.lua`. *Test*, `x86-installer`: the display
  harness clicks through every page, checks that Install is off until the
  disk is confirmed, cancels on the confirm page and finds the disk
  untouched, then runs an install to the end.
- **I11. The password** (after `login.md` L2). The installer seals a new,
  empty keyring for the disk with the login's lock-file code. *Test*: the
  first boot from the disk shows the lock, a wrong password is refused and
  the right one opens the keyring.
- **I12. NVMe as a driver process.** `hal/pc/nvme.c` out of Nebula into
  `user/drivers/storage/nvme.c` on `blockproto.h`, with read, write and
  layout endpoints; the memdisk and virtio stay the kernel's disk. *Test*:
  `x86-satahome` and `x86-partd` run again with `-device nvme`; Disk
  Benchmark against today's numbers. Then the T14.
- **I13. An update into the other slot** (item (7)'s second half).
  `pkg update kosmos` downloads the new system package, `partd` writes it
  into the slot that is not good and sets `trying`. *Test*: an installed
  disk updated to a second build, restarted into it, marked good; then a
  third build made to fail, which falls back.

---

## Decisions for Diego

Each with a recommendation first.

- **D1. Where the password is set.**
  **Recommended: in the installer**, sealed for the new disk by the login's
  own lock-file code once `login.md` L2 is built, so the flow has it where
  a person expects and there is one copy of the sealing. Until L2 lands
  the page says the password is chosen at the first start, where the
  login's first-password sheet (its D1) asks for it.
  Or: always at the first start, and the installer never sees a password.
- **D2. Kosmos's own boot partition, or Windows' ESP.**
  **Recommended: its own**, 512 MB, also beside Windows. Two slots do not
  fit reliably in a 100 MB Windows ESP, and neither system's updates can
  touch the other's files. Or: `\EFI\Kosmos\` inside Windows' ESP, which is
  what most Linux installers do, with one slot when it does not fit.
- **D3. Which system starts first.**
  **Recommended: Kosmos first**, Windows in the firmware's boot menu (F12
  on the ThinkCentre and the ThinkPad), and the loader puts Kosmos back
  first after Windows moves it. Or: Windows stays first and Kosmos is in
  the menu. Later, a chooser in the loader (Kosmos, or Windows after a key)
  is small, since the loader can start `bootmgfw.efi` itself.
- **D4. Two slots, one try.**
  **Recommended: two slots, `a` and `b`, and a new system gets one start
  to reach the desktop.** Or: three tries before falling back, which
  survives a power cut during the first boot of an update at the cost of
  three failed starts when the update is bad.
- **D5. The boot partition's size.**
  **Recommended: 512 MB**, room for two slots five times today's 46 MB
  system. Or: 256 MB, still two slots with room for growth to about
  120 MB each.
- **D6. Which partitions.**
  **Recommended: the boot partition and `/Home`**, with a separate drive
  for `/Sandboxes` offered and off by default. `/Models` stays a stick's
  or a later choice. Or: `/Sandboxes` and `/Models` always made, at fixed
  sizes.
- **D7. Bringing files from the stick.**
  **Recommended: offered, nothing ticked, and the keyring not copied
  unless ticked**: the stick's `/Home` holds a development stick's files
  (ROMs, music), which a person should choose, and passwords are better
  left where they were sealed. Or: `/Home` copied whole by default.
- **D8. The partition's type beside Windows.**
  **Recommended: a new partition in free space gets Kosmos's type; a
  partition Windows made keeps its type**, since `diskfs` already finds it
  by GUID and Windows then still sees it as its own, unformatted. Or:
  retype it to Kosmos's, so Windows' Disk Management shows it as unknown
  and does not offer to format it.
- **D9. Where the system's files come from.**
  **Recommended: the system as a package**, `kosmos`, kind `boot`, in
  `/Home/System/Boot` on a stick and from the package server on a
  netboot, the same package updates use. Or: `partd` reads the stick's ESP
  directly, which works only from a stick.
- **D10. Who may use `partd`.**
  **Recommended: Installer and `sysinstall` now**, through
  `kosmos: needs partition` from the image; Drives' *Format...* when it is
  built. Or: the installer only, with Drives given its own narrower door.
- **D11. Where Install Kosmos shows.**
  **Recommended: an icon on the desktop on a boot from a stick, and in the
  launcher pad always.** Or: only in the launcher pad.
- **D12. A disk that already has Kosmos.**
  **Recommended: offered as "Replace the system, keep /Home"**, which
  writes the boot partition and slot `a` again and leaves `/Home` as it
  is, for a machine whose boot partition was lost or never made (the
  M700 today). Or: only through updates (I13).

---

## Not here

- **Shrinking NTFS**, or any other filesystem: Kosmos does not write NTFS.
- **Installing onto NVMe** until I12.
- **Encrypting `/Home`**: `login.md` keeps that a separate decision, and
  the layout leaves room for it (a sealed kfs is still one partition).
- **Legacy BIOS machines**: Kosmos's loader is UEFI only; every machine it
  runs on is UEFI.
- **Making a stick from Kosmos.** The same pieces would do it, the USB
  driver having a layout endpoint too, and it is a later question.
