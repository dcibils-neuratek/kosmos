#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The photographs `tools/test_exif.c` reads, each with the EXIF written
into it here from known tags, and what the reader must find in it.

    python3 tools/exif_fixtures.py OUTDIR

**Two writers, neither of them the reader.** The tags are laid out by this
file from CIPA DC-008 and TIFF 6.0, in both byte orders, into an APP1
segment put in front of a JPEG that macOS's `sips` encoded; and one picture
has its EXIF written by `sips` itself (`-s make`, `-s model`), which goes
through ImageIO - the Mac's own writer, which chooses big-endian. Where a
picture names a camera, `sips -g make -g model` reads it back and its
answer goes into the manifest beside the expected one, as a second opinion
on the bytes this file wrote.

What is written into OUTDIR:

  - `orient-N-ii.jpg` and `orient-N-mm.jpg`, N 1 to 8: one picture, 64 by
    32 when upright, red top left, green top right, blue bottom left,
    yellow bottom right - **stored as a camera that was turned would store
    it**, worked out here from the tag's own definition ("the 0th row is
    the visual left-hand side" and the rest), so a decoder that turns it
    the wrong way lands a colour in the wrong corner;
  - `full-ii.jpg` and `full-mm.jpg`: every tag the viewer shows - camera,
    lens, exposure, the moment, a place with its altitude - and a thumbnail
    in IFD1, itself a JPEG `sips` made;
  - `sips.jpg`: the camera written by `sips`;
  - `none.jpg`: no EXIF at all;
  - files the reader must refuse or read around: an IFD past the end, an
    IFD that loops back to itself, an Exif IFD that points at IFD0, a
    segment cut off in the middle of its IFD, a value whose offset is past
    the end, and a count of four thousand million rationals;
  - `manifest.txt`: `name|key=value|key=value...`, one picture a line.
"""

import os
import struct
import subprocess
import sys
import zlib

RED, GREEN, BLUE, YELLOW = (255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0)
VW, VH = 64, 32


# --- pictures --------------------------------------------------------------

def chunk(tag, body):
    return (struct.pack(">I", len(body)) + tag + body
            + struct.pack(">I", zlib.crc32(tag + body) & 0xffffffff))


def png(w, h, pixel):
    rows = b"".join(b"\0" + b"".join(bytes(pixel(x, y)) for x in range(w)) for y in range(h))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def visual(x, y):
    """The upright picture: four quarters, each 32 by 16, so every edge
    between colours falls on a JPEG block's edge."""
    left, top = x < VW // 2, y < VH // 2
    return (RED if left else GREEN) if top else (BLUE if left else YELLOW)


def stored(orientation):
    """The picture as a camera turned that way stores it: its size, and
    the visual pixel each stored pixel is. TIFF 6.0, Orientation:

      1  0th row the top,    0th column the left
      2  0th row the top,    0th column the right
      3  0th row the bottom, 0th column the right
      4  0th row the bottom, 0th column the left
      5  0th row the left,   0th column the top
      6  0th row the right,  0th column the top
      7  0th row the right,  0th column the bottom
      8  0th row the left,   0th column the bottom
    """
    o = orientation

    if o <= 4:
        w, h = VW, VH
    else:
        w, h = VH, VW

    def at(c, r):                   # stored column c, row r -> visual (x, y)
        if o == 1: return c, r
        if o == 2: return VW - 1 - c, r
        if o == 3: return VW - 1 - c, VH - 1 - r
        if o == 4: return c, VH - 1 - r
        if o == 5: return r, c
        if o == 6: return VW - 1 - r, c
        if o == 7: return VW - 1 - r, VH - 1 - c
        return r, VH - 1 - c        # 8

    return w, h, lambda c, r: visual(*at(c, r))


def sips_jpeg(work, name, png_bytes):
    """A JPEG of the PNG, by macOS's encoder, at its best quality."""
    src = os.path.join(work, name + ".png")
    out = os.path.join(work, name + ".jpg")

    with open(src, "wb") as f:
        f.write(png_bytes)

    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "best", src,
                    "--out", out], check=True, capture_output=True)

    with open(out, "rb") as f:
        return f.read()


def without_app1(jpeg):
    """The JPEG with every APP1 taken out, so the one put in is the only one."""
    out, at = bytearray(jpeg[:2]), 2

    while at + 4 <= len(jpeg) and jpeg[at] == 0xFF:
        marker = jpeg[at + 1]

        if marker == 0xDA:
            break

        length = struct.unpack(">H", jpeg[at + 2:at + 4])[0]

        if marker != 0xE1:
            out += jpeg[at:at + 2 + length]

        at += 2 + length

    return bytes(out + jpeg[at:])


def with_app1(jpeg, tiff):
    """The TIFF block as an APP1 'Exif' segment, straight after SOI."""
    body = b"Exif\0\0" + tiff
    assert len(body) + 2 < 65536
    return jpeg[:2] + b"\xff\xe1" + struct.pack(">H", len(body) + 2) + body + without_app1(jpeg)[2:]


# --- TIFF ------------------------------------------------------------------

SHORT, LONG, RATIONAL, ASCII, BYTE, UNDEFINED = 3, 4, 5, 2, 1, 7


class Tiff:
    """A TIFF block laid out by hand: IFDs and their values, in one order."""

    def __init__(self, big):
        self.e = ">" if big else "<"
        self.big = big

    def ifd_bytes(self, at, entries, next_at):
        """An IFD at offset `at`, its long values after it. Returns the bytes
        and where each tag's value landed (for the orientation's offset)."""
        e = self.e
        head = struct.pack(e + "H", len(entries))
        tail_at = at + 2 + 12 * len(entries) + 4
        body, tail, where = b"", b"", {}

        for tag, kind, count, value in entries:
            if isinstance(value, int):
                raw = struct.pack(e + {SHORT: "H", LONG: "I", BYTE: "B"}[kind], value)
            else:
                raw = value

            if len(raw) <= 4:
                field = raw + b"\0" * (4 - len(raw))
                where[tag] = ("inline", len(body))
            else:
                field = struct.pack(e + "I", tail_at + len(tail))
                where[tag] = ("tail", tail_at + len(tail))
                tail += raw + (b"\0" if len(raw) % 2 else b"")

            body += struct.pack(e + "HHI", tag, kind, count) + field

        for tag, (how, n) in list(where.items()):
            where[tag] = at + 2 + n + 8 if how == "inline" else n

        return head + body + struct.pack(e + "I", next_at) + tail, where

    def rationals(self, *pairs):
        return b"".join(struct.pack(self.e + "II", n, d) for n, d in pairs)

    def header(self, ifd0):
        return (b"MM\0*" if self.big else b"II*\0") + struct.pack(self.e + "I", ifd0)


def ascii(text):
    raw = text.encode() + b"\0"
    return (ASCII, len(raw), raw)


def entry(tag, kind_count_value):
    kind, count, value = kind_count_value
    return (tag, kind, count, value)


def short(v):
    return (SHORT, 1, v)


def long_(v):
    return (LONG, 1, v)


def orientation_tiff(big, o):
    """Make, Model and the Orientation: what a phone writes at least."""
    t = Tiff(big)
    entries = [entry(0x010F, ascii("Kosmos")), entry(0x0110, ascii("Test Camera")),
               entry(0x0112, short(o))]
    ifd, where = t.ifd_bytes(8, entries, 0)
    return t.header(8) + ifd, where[0x0112]


def full_tiff(big, thumb):
    """Every tag the viewer shows, the place, and a thumbnail in IFD1."""
    t = Tiff(big)
    # Laid out in order: IFD0 at 8, then the Exif IFD, the GPS IFD, IFD1,
    # and the thumbnail's bytes; each placed after the last one's end.
    exif_entries = [
        (0x829A, RATIONAL, 1, t.rationals((1, 250))),
        (0x829D, RATIONAL, 1, t.rationals((56, 10))),
        entry(0x8827, short(200)),
        entry(0x9003, ascii("2026:11:14 18:42:07")),
        entry(0x9209, short(16)),
        (0x920A, RATIONAL, 1, t.rationals((23, 1))),
        entry(0xA001, short(1)),
        entry(0xA002, long_(64)),
        entry(0xA003, short(32)),
        entry(0xA434, ascii("XF23mmF1.4 R LM WR")),
    ]
    gps_entries = [
        (1, ASCII, 2, b"N\0"),
        (2, RATIONAL, 3, t.rationals((48, 1), (25, 1), (1596, 100))),
        (3, ASCII, 2, b"W\0"),
        (4, RATIONAL, 3, t.rationals((4, 1), (29, 1), (3300, 100))),
        (5, BYTE, 1, 0),
        (6, RATIONAL, 1, t.rationals((1250, 100))),
    ]

    def size_of(entries):
        return len(t.ifd_bytes(0, entries, 0)[0])

    ifd0_entries = lambda exif_at, gps_at: [            # noqa: E731
        entry(0x010F, ascii("Fujifilm")),
        entry(0x0110, ascii("X-T5")),
        entry(0x0112, short(1)),
        entry(0x0131, ascii("Kosmos exif_fixtures")),
        entry(0x0132, ascii("2026:11:15 09:10:00")),
        entry(0x8769, long_(exif_at)),
        entry(0x8825, long_(gps_at)),
    ]
    ifd0_size = size_of(ifd0_entries(0, 0))
    exif_at = 8 + ifd0_size
    gps_at = exif_at + size_of(exif_entries)
    ifd1_at = gps_at + size_of(gps_entries)
    ifd1_entries = lambda at: [(0x0103, SHORT, 1, 6), entry(0x0201, long_(at)),   # noqa: E731
                               entry(0x0202, long_(len(thumb)))]
    thumb_at = ifd1_at + size_of(ifd1_entries(0))

    ifd0, _ = t.ifd_bytes(8, ifd0_entries(exif_at, gps_at), ifd1_at)
    exif, _ = t.ifd_bytes(exif_at, exif_entries, 0)
    gps, _ = t.ifd_bytes(gps_at, gps_entries, 0)
    ifd1, _ = t.ifd_bytes(ifd1_at, ifd1_entries(thumb_at), 0)
    block = t.header(8) + ifd0 + exif + gps + ifd1
    assert len(block) == thumb_at, (len(block), thumb_at)
    return block + thumb


def hostile_tiffs(big):
    """What the reader must refuse, or read around."""
    t = Tiff(big)
    e = t.e
    out = {}

    # IFD0 far past the end.
    out["past-end"] = (t.header(0x00FFFFF0) + b"\0" * 16, "refused")

    # IFD0's next IFD is IFD0: a loop.
    ifd, _ = t.ifd_bytes(8, [entry(0x010F, ascii("Loop"))], 8)
    out["loop"] = (t.header(8) + ifd, "refused")

    # The Exif IFD pointer points at IFD0.
    ifd, _ = t.ifd_bytes(8, [entry(0x8769, long_(8))], 0)
    out["exif-loop"] = (t.header(8) + ifd, "refused")

    # A count of entries that runs past the block.
    out["count-past"] = (t.header(8) + struct.pack(e + "H", 0xFFFF) + b"\0" * 24, "refused")

    # A value whose offset is past the end: the Make is left out and
    # counted, and the Model beside it is still read. Two entries, then the
    # next offset, then the Model's eleven bytes at 8 + 2 + 24 + 4 = 38.
    model = b"Still Read\0"
    ifd = (struct.pack(e + "H", 2)
           + struct.pack(e + "HHII", 0x010F, ASCII, 40, 0x7FFFFFF0)
           + struct.pack(e + "HHII", 0x0110, ASCII, len(model), 38)
           + struct.pack(e + "I", 0) + model)
    out["bad-value"] = (t.header(8) + ifd, "found|bad=1|model=Still Read|make=")

    # Four thousand million rationals: a size that must not wrap. IFD0 at 8
    # is 18 bytes, one entry pointing at the Exif IFD at 26, whose one
    # entry claims the count.
    ifd0 = struct.pack(e + "H", 1) + struct.pack(e + "HHII", 0x8769, LONG, 1, 26) + struct.pack(e + "I", 0)
    huge = struct.pack(e + "H", 1) + struct.pack(e + "HHII", 0x829A, RATIONAL, 0xFFFFFFFF, 8) \
        + struct.pack(e + "I", 0)
    out["huge-count"] = (t.header(8) + ifd0 + huge, "found|bad=1")

    return out


# --- the fixtures ----------------------------------------------------------

def sips_says(path):
    """`sips -g make -g model`, as a dict, or {} when sips cannot say."""
    try:
        said = subprocess.run(["sips", "-g", "make", "-g", "model", path],
                              capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return {}

    out = {}

    for line in said.splitlines()[1:]:
        key, _, value = line.strip().partition(": ")

        if key in ("make", "model"):
            out[key] = value.strip()

    return out


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: exif_fixtures.py OUTDIR")

    out = sys.argv[1]
    work = os.path.join(out, "work")
    os.makedirs(work, exist_ok=True)
    lines = []

    def put(name, data):
        with open(os.path.join(out, name), "wb") as f:
            f.write(data)
        return os.path.join(out, name)

    def second_opinion(path, line):
        said = sips_says(path)

        if "make" in said:
            line += "|sips_make=" + said["make"]
        if "model" in said:
            line += "|sips_model=" + said["model"]

        return line

    # Turned pictures, every orientation, both byte orders.
    for o in range(1, 9):
        w, h, pixel = stored(o)
        body = sips_jpeg(work, "orient-%d" % o, png(w, h, pixel))

        for big in (False, True):
            tiff, at = orientation_tiff(big, o)
            data = with_app1(body, tiff)
            name = "orient-%d-%s.jpg" % (o, "mm" if big else "ii")
            # Where the orientation's value sits in the file: SOI, the
            # APP1 marker and length, "Exif\0\0", then the TIFF offset.
            at_file = 2 + 4 + 6 + at
            path = put(name, data)
            lines.append(second_opinion(path,
                         "%s|result=found|orientation=%d|orientation_at=%d|big=%d|make=Kosmos"
                         "|model=Test Camera|upright=%dx%d"
                         % (name, o, at_file, int(big), VW, VH)))

    # Every tag, both byte orders, with a thumbnail.
    thumb = sips_jpeg(work, "thumb", png(16, 8, lambda x, y: GREEN))
    base = sips_jpeg(work, "full", png(VW, VH, visual))

    for big in (False, True):
        name = "full-%s.jpg" % ("mm" if big else "ii")
        path = put(name, with_app1(base, full_tiff(big, thumb)))
        lines.append(second_opinion(path,
                     "%s|result=found|orientation=1|big=%d|make=Fujifilm|model=X-T5"
                     "|lens=XF23mmF1.4 R LM WR|software=Kosmos exif_fixtures"
                     "|taken=2026:11:14 18:42:07|exposure=1/250|fnumber=56/10|focal=23/1"
                     "|iso=200|flash=16|colour=1|width=64|height=32"
                     "|lat=48/1 25/1 1596/100|latref=N|lon=4/1 29/1 3300/100|lonref=W"
                     "|alt=1250/100|altref=0|thumb=%d|upright=%dx%d"
                     % (name, int(big), len(thumb), VW, VH)))

    # Written by the Mac's own writer.
    plain = os.path.join(work, "plain.jpg")
    with open(plain, "wb") as f:
        f.write(without_app1(base))
    sipsed = os.path.join(out, "sips.jpg")
    subprocess.run(["sips", "-s", "make", "Fujifilm", "-s", "model", "X100VI", plain,
                    "--out", sipsed], check=True, capture_output=True)
    lines.append(second_opinion(sipsed, "sips.jpg|result=found|make=Fujifilm|model=X100VI"
                                        "|upright=%dx%d" % (VW, VH)))

    # None at all.
    put("none.jpg", without_app1(base))
    lines.append("none.jpg|result=none|upright=%dx%d" % (VW, VH))

    # Hostile and broken, both byte orders.
    for big in (False, True):
        for kind, (tiff, expect) in sorted(hostile_tiffs(big).items()):
            name = "%s-%s.jpg" % (kind, "mm" if big else "ii")
            put(name, with_app1(base, tiff))
            lines.append("%s|result=%s|upright=%dx%d" % (name, expect, VW, VH))

        # Cut off in the middle of IFD0, as a read of a file's first bytes
        # would be if the segment were longer than what was read.
        whole = with_app1(base, full_tiff(big, thumb))
        name = "truncated-%s.jpg" % ("mm" if big else "ii")
        put(name, whole[:2 + 4 + 6 + 8 + 2 + 12 * 3])
        lines.append("%s|result=refused" % name)

    with open(os.path.join(out, "manifest.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")

    print("exif_fixtures: %d pictures in %s" % (len(lines), out))


if __name__ == "__main__":
    main()
