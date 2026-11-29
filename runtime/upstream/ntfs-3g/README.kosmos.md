# ntfs-3g, as vendored

The `2022.10.3` tag of `github.com/tuxera/ntfs-3g`, **byte for byte as
released**: `https://github.com/tuxera/ntfs-3g/archive/refs/tags/2022.10.3.tar.gz`,
900,425 bytes, SHA-256
`8bd7749ea9d8534c9f0664d48b576e90b96d45ec8803c9427f6ffaa2f0dde299`, fetched
on 28 November 2026. By Anton Altaparmakov, Szabolcs Szakacsits, Jean-Pierre
André and its other authors (`AUTHORS`, `CREDITS`): the library under the
LGPL 2 or later (`COPYING.LIB`), the programs under the GPL 2 or later
(`COPYING`).

## Why this is here

NTFS sticks read at `/Drives` (`docs/drives.md`, *NTFS*; `roadmap.md`,
daily driver 8): the format Windows writes, read by the library every Linux
reads it with, rather than NTFS written again from the volume's own
structures - runs, attribute lists, B+ tree indexes, compression, sparse
files and the fix-ups on every record are where a reader of our own would
be wrong for a year.

## What is here, and what is done with it

A subset of the release: `include/ntfs-3g/` and `libntfs-3g/` whole, and
from `ntfsprogs/` only what `mkntfs` and the suites need. Nothing is
changed. What the port needs is a build step and a platform beside it,
in `runtime/ports/ntfs-3g/`:

  - `kosmos/config.h` and `kosmos_ntfs.h`, forced in front of every file,
    say what Kosmos's POSIX layer (`runtime/posix/`) has; `include/pwd.h`
    and `grp.h` say there are no users;
  - `kosmos_volume.c` is the device - `libntfs-3g`'s table of operations,
    over sectors from the USB driver - and the one door the NTFS server
    (`user/servers/ntfs.c`) reads a volume through, mounted read only;
  - `host/config.h` builds the same library for this Mac, where `mkntfs`
    and `tools/ntfsput.c` make the suites' stick and `tools/ntfsls.c` reads
    it through `kosmos_volume.c` (`tools/test_ntfs.py`).

`win32_io.c`, `ioctl.c` and `unix_io.c` are left out of the machine's
build (`NTFS_LIB_SRCS` in the Makefile): Kosmos's device is its own.
