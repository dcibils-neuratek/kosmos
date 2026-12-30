#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
The good inputs `tools/test_broken.c` breaks, into one folder a reader.

    python3 tools/broken/inputs.py OUT TESTS PICTURES TILES TEST_BROKEN

Most come from the readers' own tests, built with `tools/broken/keepcc` into
TESTS and run here. The rest are files in the tree, small ones made here, and
a volume macOS makes.
"""

import glob
import gzip
import hashlib
import os
import shutil
import struct
import subprocess
import sys
import zlib
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import scratch                                              # noqa: E402

OUT, TESTS, PICTURES, TILES, BROKEN = sys.argv[1:6]
MOST = 300                      # inputs of one reader, of every size there is


def keep(reader, data):
    folder = os.path.join(OUT, reader)
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, hashlib.sha256(data).hexdigest()[:16]), "wb") as f:
        f.write(data)


def run(test):
    env = dict(os.environ, KEEP_INTO=OUT)
    argv = [os.path.join(TESTS, test[0])] + test[1:]
    try:
        subprocess.run(argv, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
    except subprocess.TimeoutExpired:
        sys.exit("inputs: %s did not end" % test[0])


def http():
    page = b"<html><body>Hello</body></html>" * 20
    head = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n"
    squeezed = gzip.compress(page)
    chunks = b"".join(b"%x;a=b\r\n%s\r\n" % (len(page[i:i + 50]), page[i:i + 50]) for i in range(0, len(page), 50))
    yield head + b"Content-Length: %d\r\n\r\n" % len(page) + page
    yield head + b"Transfer-Encoding: chunked\r\n\r\n" + chunks + b"0\r\nX-After: 1\r\n\r\n"
    yield head + b"Content-Encoding: gzip\r\nContent-Length: %d\r\n\r\n" % len(squeezed) + squeezed
    yield (head + b"Content-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n%x\r\n" % len(squeezed)
           + squeezed + b"\r\n0\r\n\r\n")
    yield head + b"Connection: close\r\n\r\n" + page
    yield b"HTTP/1.1 302 Found\r\nLocation: https://kosmos.test/other\r\nContent-Length: 0\r\n\r\n"
    yield b"HTTP/1.1 100 Continue\r\n\r\n" + head + b"Content-Length: 2\r\n\r\nok"
    yield b"HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 10-19/200\r\nContent-Length: 10\r\n\r\n0123456789"


def ftp():
    yield (b"220-Welcome\r\n to this server\r\n220 Ready\r\n331 Password please\r\n230 In\r\n"
           b"211-Features:\r\n MLST type*;size*;modify*;\r\n UTF8\r\n EPSV\r\n211 End\r\n")
    yield b'257 "/home/a ""quoted"" one" is the folder\r\n229 Entering Extended Passive Mode (|||50123|)\r\n'
    yield b"227 Entering Passive Mode (192,168,1,20,195,80)\r\n213 20261230185600.123\r\n"
    yield (b"type=dir;modify=20261230101010; Photos\r\ntype=file;size=12345;modify=20261201000000; a b.txt\r\n"
           b"type=cdir; .\r\ntype=OS.unix=slink:/x;size=3; link\r\n")
    yield (b"total 8\r\ndrwxr-xr-x  2 me  staff   4096 Dec 30 10:10 Photos\r\n"
           b"-rw-r--r--  1 me  staff  12345 Jan  2  2025 a b.txt\r\nlrwxr-xr-x 1 me s 3 Dec 30 10:10 l -> a\r\n"
           b"12-30-26  10:10AM       <DIR>          Windows\r\n12-30-26  10:10AM             12345 b.txt\r\n")


def entry83(name, attribute, cluster, size):
    return struct.pack("<11sBBBHHHHHHHI", name, attribute, 0, 0, 0x5000, 0x5B9E, 0x5B9E, cluster >> 16,
                       0x5000, 0x5B9E, cluster & 0xFFFF, size)


def long_name(text, short):
    total = 0
    for c in short:
        total = ((total & 1) << 7 | total >> 1) + c & 0xFF
    units = [ord(c) for c in text] + [0]
    units += [0xFFFF] * (-len(units) % 13)
    out = []
    for i in range(len(units) // 13):
        u = units[i * 13:i * 13 + 13]
        order = i + 1 | (0x40 if (i + 1) * 13 >= len(units) else 0)
        out.insert(0, struct.pack("<B5HBBB6HH2H", order, *u[:5], 0x0F, 0, total, *u[5:11], 0, *u[11:]))
    return b"".join(out) + entry83(short, 0x20, 5, 1234)


def fat():
    folder = (entry83(b"KOSMOS     ", 0x08, 0, 0) + entry83(b"PHOTOS     ", 0x10, 3, 0)
              + long_name("A letter with a long name.text", b"ALETTE~1TEX")
              + long_name("Montevideo \u00f1and\u00fa.jpg", b"MONTEV~1JPG") + bytes(64))
    end = bytes(510 - 90) + b"\x55\xaa"
    fat32 = (b"\xeb\x58\x90MSDOS5.0" + struct.pack("<HBHBHHBHHHII", 512, 8, 32, 2, 0, 0, 0xF8, 0, 63, 255, 0, 2000000)
             + struct.pack("<IHHIHH12sBBBI11s8s", 2000, 0, 0, 2, 1, 6, bytes(12), 0x80, 0, 0x29, 1,
                           b"KOSMOS     ", b"FAT32   ") + end)
    yield fat32 + folder
    fat16 = (b"\xeb\x3c\x90MSDOS5.0" + struct.pack("<HBHBHHBHHHII", 512, 4, 1, 2, 512, 65000, 0xF8, 64, 63, 255, 0, 0)
             + struct.pack("<BBBI11s8s", 0x80, 0, 0x29, 1, b"KOSMOS     ", b"FAT16   "))
    yield fat16.ljust(510, b"\0") + b"\x55\xaa" + folder
    exfat = (b"\xeb\x76\x90EXFAT   " + bytes(53)
             + struct.pack("<QQIIIIIIHHBBBBB", 0, 2000000, 128, 256, 512, 30000, 4, 1, 0x100, 0, 9, 6, 1, 0x80, 1))
    name = "A photograph.jpeg".encode("utf-16-le")
    entries = [struct.pack("<BBHHHIIIBBBBB7x", 0x85, 3, 0, 0x20, 0, 1, 1, 1, 0, 0, 0, 0, 0),
               struct.pack("<BBBBHHQIIQ", 0xC0, 1, 0, 17, 0, 0, 1234, 0, 9, 1234)]
    entries += [struct.pack("<BB30s", 0xC1, 0, name[i:i + 30]) for i in range(0, len(name), 30)]
    group = bytearray(b"".join(entries))
    total = 0
    for i, b in enumerate(group):
        if i not in (2, 3):
            total = ((total << 15 | total >> 1) & 0xFFFF) + b & 0xFFFF
    struct.pack_into("<H", group, 2, total)
    label = struct.pack("<BB22s8x", 0x83, 6, "Kosmos".encode("utf-16-le"))
    bitmap = struct.pack("<BB18xIQ", 0x81, 0, 2, 3750)
    yield exfat.ljust(510, b"\0") + b"\x55\xaa" + label + bitmap + bytes(group) + bytes(32)


def partitions():
    blocks = 96
    guid = bytes(range(16))
    kind = bytes.fromhex("28732ac11ff8d211ba4b00a0c93ec93b")
    table = b"".join(struct.pack("<16s16sQQQ72s", kind, bytes([i]) * 16, 34 + i * 8, 40 + i * 8, 0,
                                 ("Part %d" % i).encode("utf-16-le")) for i in range(3)).ljust(128 * 128, b"\0")

    def head(at, other, array):
        h = struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0, at, other, 34, blocks - 34, guid,
                        array, 128, 128, zlib.crc32(table))
        return (h[:16] + struct.pack("<I", zlib.crc32(h)) + h[20:]).ljust(512, b"\0")

    mbr = bytes(446) + struct.pack("<B3sB3sII", 0, b"\0\2\0", 0xEE, b"\xff" * 3, 1, blocks - 1) + bytes(48) + b"\x55\xaa"
    disk = bytearray(blocks * 512)
    disk[:512] = mbr
    disk[512:1024] = head(1, blocks - 1, 2)
    disk[1024:1024 + len(table)] = table
    disk[(blocks - 33) * 512:(blocks - 1) * 512] = table
    disk[(blocks - 1) * 512:] = head(blocks - 1, 1, blocks - 33)
    yield bytes(disk)
    old = bytearray(blocks * 512)
    old[446:462] = struct.pack("<B3sB3sII", 0x80, b"\0\2\0", 0x0C, b"\xff" * 3, 8, 60)
    old[510:512] = b"\x55\xaa"
    yield bytes(old)


def elf():
    code = b"\x90" * 200
    head = struct.pack("<16sHHIQQQIHHHHHH", b"\x7fELF\2\1\1", 2, 62, 1, 0x40000000, 64, 0, 0, 64, 56, 2, 0, 0, 0)
    parts = (struct.pack("<IIQQQQQQ", 1, 5, 0x1000, 0x40000000, 0x40000000, len(code), len(code), 0x1000)
             + struct.pack("<IIQQQQQQ", 1, 6, 0x2000, 0x40001000, 0x40001000, 64, 9000, 0x1000))
    yield (head + parts).ljust(0x1000, b"\0") + code.ljust(0x1000, b"\0") + b"d" * 64


def wireguard():
    def pieces(*all_):
        return b"".join(struct.pack("<H", len(p)) + p for p in all_)

    ip = struct.pack(">BBHHHBBH4s4s", 0x45, 0, 28, 1, 0, 64, 17, 0, bytes([10, 9, 0, 2]), bytes([1, 1, 1, 1]))
    yield pieces(struct.pack("<II", 1, 7) + bytes(140), struct.pack("<III", 2, 7, 7) + bytes(80),
                 struct.pack("<II", 3, 7) + bytes(56), struct.pack("<IIQ", 4, 7, 0) + bytes(48), ip + bytes(8))


def hfsplus():
    """A volume macOS makes, a megabyte or two, with folders in folders."""
    if shutil.which("hdiutil") is None:
        return
    work = scratch.directory("broken-hfs")
    image, there = os.path.join(work, "v.dmg"), os.path.join(work, "there")
    os.mkdir(there)
    subprocess.check_call(["hdiutil", "create", "-quiet", "-size", "2m", "-fs", "HFS+", "-volname", "Broken",
                           "-layout", "NONE", image])
    subprocess.check_call(["hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", there, image])
    try:
        os.makedirs(os.path.join(there, "Notes/Deep"))
        for i in range(12):
            with open(os.path.join(there, "Notes/file number %d.txt" % i), "wb") as f:
                f.write(b"x" * (i * 700))
        with open(os.path.join(there, "Notes/Deep/letter.txt"), "wb") as f:
            f.write(b"a letter\n" * 500)
    finally:
        subprocess.check_call(["hdiutil", "detach", "-quiet", there])
    with open(image, "rb") as f:
        yield f.read()


def pdf_page():
    yield (b"BT /F1 12 Tf 72.25 -.5 Td [(Hello\\050 \\) (a(b)c)) -120 <48656C6C6F7>] TJ ET % a note\n"
           b"q 1 0 0 1 .23999999 0 cm /Im1 Do Q 0.5 0.5 0.5 rg 10 10 100 50 re f*\n"
           b"/Span <</MCID 0 /Lang (en)>> BDC (line\\\nbroken\\n) Tj EMC BI /W 8 ID \x01\x02\xff EI\n")


def pdf_font():
    """A few glyphs of a font as a PDF carries them, with a map of characters and without."""
    for path in ("assets/fonts/Inter-Regular.ttf", "assets/fonts/FiraMono-Regular.ttf"):
        with open(path, "rb") as f:
            font = f.read()
        count = struct.unpack_from(">H", font, 4)[0]
        table = {}
        for i in range(count):
            tag, _, at, size = struct.unpack_from(">4sIII", font, 12 + 16 * i)
            table[tag] = font[at:at + size]
        glyphs = 20
        wide = struct.unpack_from(">h", table[b"head"], 50)[0]
        ends = struct.unpack_from(">%d%s" % (glyphs + 1, "I" if wide else "H"), table[b"loca"])
        last = ends[-1] * (1 if wide else 2)
        chosen = {
            b"glyf": table[b"glyf"][:last], b"head": table[b"head"], b"hhea": bytearray(table[b"hhea"]),
            b"hmtx": table[b"hmtx"][:glyphs * 4], b"loca": table[b"loca"][:(glyphs + 1) * (4 if wide else 2)],
            b"maxp": bytearray(table[b"maxp"]), b"post": table[b"post"][:32],
        }
        struct.pack_into(">H", chosen[b"hhea"], 34, glyphs)
        struct.pack_into(">H", chosen[b"maxp"], 4, glyphs)
        for mapped in (False, True):
            if mapped:
                chosen[b"cmap"] = struct.pack(">HHHHIHHHHHHHHHHHHHH", 0, 1, 3, 1, 12, 4, 32, 0, 4, 4, 1, 0,
                                              50, 0xFFFF, 0, 32, 0xFFFF, 0xFFE2, 1) + bytes(4)
            head, body = struct.pack(">IHHHH", 0x10000, len(chosen), 64, 2, 48), b""
            for tag in sorted(chosen):
                data = bytes(chosen[tag])
                head += struct.pack(">4sIII", tag, 0, 12 + 16 * len(chosen) + len(body), len(data))
                body += data + bytes(-len(data) % 4)
            yield head + body
    # Outlines of the other kind, which no font in the tree has.
    yield from files("/System/Library/Fonts/**/*.otf", 20000)


def files(pattern, most):
    for path in sorted(glob.glob(pattern, recursive=True)):
        if 0 < os.path.getsize(path) <= most:
            with open(path, "rb") as f:
                yield f.read()


def main():
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(OUT)

    for make in (http, ftp, fat, partitions, elf, wireguard, hfsplus, pdf_page, pdf_font):
        for data in make():
            keep(make.__name__, data)

    subprocess.check_call([BROKEN, "--make", OUT])

    for pattern in (PICTURES + "/pictures/*.*", PICTURES + "/exif/*.jpg", "assets/images/*", "assets/www/*"):
        for data in files(pattern, 70000):
            keep("picture", data)
    for data in files(PICTURES + "/exif/*.jpg", 70000):
        keep("exif", data)
    for pattern in ("tools/feeds/*", "assets/**/*.svg", "tools/fixtures/**/*.xml"):
        for data in files(pattern, 30000):
            keep("xml", data)

    drawings = [p for p in sorted(glob.glob("assets/**/*.svg", recursive=True)) if os.path.getsize(p) < 12000][::7]
    tests = [["test_" + t] for t in ("usbdecode uvcdecode uacdecode mididecode btdecode bthid l2cap btle storagedecode "
                                     "ieee80211 station iwx dnsmsg netprobe smbrpc icy irc ssh vt zrle gunzip mail "
                                     "elfimage keyfile edid smbiosdecode").split()]
    tests += [["test_svg"] + drawings, ["test_glb", "assets/models/cessna172/cessna_172.glb"],
              ["test_map", TILES], ["test_exif", PICTURES + "/exif"]]
    with ThreadPoolExecutor(8) as pool:
        list(pool.map(run, tests))

    for reader in sorted(os.listdir(OUT)):
        folder = os.path.join(OUT, reader)
        kept = sorted((os.path.join(folder, n) for n in os.listdir(folder)), key=os.path.getsize)
        small = [p for p in kept if os.path.getsize(p) <= 100000]
        for path in set(kept) - set(small or kept):
            os.remove(path)
        kept = small or kept
        step = max(1.0, len(kept) / MOST)
        chosen = {kept[len(kept) - 1 - int(i * step)] for i in range(min(len(kept), MOST))}
        print("%-14s %4d inputs, the largest %d bytes" % (reader, len(chosen), os.path.getsize(kept[-1])))
        for path in set(kept) - chosen:
            os.remove(path)


main()
