#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
**Transfer, T3 to T5** (`docs/transfer.md`): an SFTP server on this Mac as
a place under `/Network`, read from, written to, and copied with by `cp
--job`, on a machine booted with a network card and a disk.

The server is `tools/test_netfs_peer.c` - the SSH Kit's own server half,
signing one account in by its password, with the Mac's own
`/usr/libexec/sftp-server` behind `subsystem sftp` - started on a port of
its own, serving a scratch folder made here. The guest reaches it as
10.0.2.2, as `run_share.py` reaches `smbpeer`. Why not the Mac's `sshd`: it
signs a password in through PAM and this user's real password.

What is checked, every answer held to the bytes on the Mac:

- **A probe**: the server answers, its key proved, no password asked.
- **A wrong password** refused as that, in words.
- **Signed in**: `/Network` lists the server, named as it was typed; its
  folder is the server's tree from `/`, so the scratch folder is
  `/Network/10.0.2.2/<its path on the Mac>`; a listing with sizes and the
  server's dates.
- **Read**: a file of every byte value, whole and from an offset.
- **Written** (T4): a file of every byte value written whole; a folder
  made; a rename into it; a delete. Each looked at on the Mac.
- **The copy job** (T5): a folder and a file copied down into `/Home` -
  the folder made, then its files, each through `.part`; the file's name
  already taken, so it is set aside and asked about while the rest goes
  on, then answered "replace" for the rest; and the same folder copied up
  to the server.
- **Resumed**: a second server on the same folder that drops each
  connection, without a word, once 2 MB have passed - a 2.5 MB copy is cut
  in its second megabyte and leaves a `.part` of one megabyte; the server is
  tried again by the file server on its own clock; the job run again on
  the same list compares the `.part`'s last 64 KB with the source and goes
  on from its end, and the file is the Mac's bytes.

**FTP and FTPS** (T7), on `tools/ftppeer.py`, the same server
`tools/test_ftp.c` holds the FTP Kit to:

- **Plain FTP**: a probe says the server has no TLS (KEY's algorithm
  "none"), so a window can say so before a password goes; a wrong password
  refused in the server's words; signed in, `/Network` lists it, and every
  byte value is read, whole and from an offset, written, a folder made, a
  rename, a delete; the copy job copies a file down.
- **Explicit FTPS** (`ftps://` on a port not 990, `AUTH TLS` required): a
  probe shows the certificate's key; a sign-in expecting another key is
  refused as "is not the server it was"; expecting the one shown, signed
  in, and a file read through TLS on both connections.

Implicit FTPS, on port 990, is `test_ftp.c`'s: the guest would need this
Mac to listen on a port under 1024.

**The window** (T6), `--window`: a machine booted with the desktop and
Telnet, as `run_chat.py --window` boots it, and Transfer driven by its
controls' names through `automate.lua`:

- Connect..., the address, the user, the password: the plain FTP server
  said to offer no encryption, and Connect Without Encryption;
- the server's side lists the server's folder, the computer's side
  `/Home`;
- a file chosen on the server's side and Download: a copy job, done, and
  the file in `/Home` the server's bytes;
- a file chosen on this computer's side and Upload: on the Mac;
- the same file uploaded again: asked about, Keep Both, and the copy on
  the Mac under the next free name beside the first;
- the saved server's file holds its protocol, `protocol = "ftp"`, and no
  password;
- **a copy's own buttons** (`docs/transfer.html`): with Pause All held, an
  upload waits and its row offers Stop alone; Stop, and the row offers
  Resume and Remove; Resume All, then the row's Resume, and the copy is
  done, on the Mac whole, its row offering Show - each pressed by its
  published name, `button/Stop row.bin`, the function a click on the row
  runs;
- Disconnect;
- **Connect to Server with an `ftps://` address**, as Tracker opens it: an
  explicit FTPS server's key said to be new, Connect, the key kept in
  `known_hosts` under `ftps://host:port`, signed in, and its place under
  `/Network` opened in Tracker, listing the server's file; and an `ftp://`
  address said to cross the network unencrypted before a password is
  typed.

Usage: run_transfer.py IMAGE [--window]
"""

import hashlib
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

PEER = os.path.join(ROOT, "build", "host", "test_netfs_peer")
PEER_SRCS = ["tools/test_netfs_peer.c", "user/kits/ssh/ssh.c", "user/kits/ssh/ssh_conn.c",
             "user/kits/ssh/sftp.c", "user/kits/ssh/sftp_client.c",
             "user/kits/crypto/crypto.c", "user/kits/crypto/ed25519.c",
             "runtime/upstream/bearssl/src/hash/sha2big.c",
             "runtime/upstream/bearssl/src/codec/dec64be.c",
             "runtime/upstream/bearssl/src/codec/enc64be.c"]
FTPPEER = os.path.join(HERE, "ftppeer.py")
ACCOUNT = "kosmos"
BIG = 2560 * 1024               # cut in its second megabyte
CUT = 2000 * 1000               # bytes a connection of the second peer carries

# A disk for `/Home`: the copy job writes in pieces, which only a disk does.
_DISK = os.path.join(scratch.directory("transfer"), "disk.img")
subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "64"],
               check=True, capture_output=True, cwd=ROOT)
os.environ["KOSMOS_DISK"] = _DISK


def peer_binary():
    """The peer, built here when it is not there or older than its sources
    (`make` builds the same with `host-check`)."""
    newest = max(os.stat(os.path.join(ROOT, s)).st_mtime for s in PEER_SRCS)

    if os.path.exists(PEER) and os.stat(PEER).st_mtime >= newest:
        return PEER

    os.makedirs(os.path.dirname(PEER), exist_ok=True)
    subprocess.run(["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-O1",
                    "-Iuser/include", "-Iruntime/upstream/bearssl/inc",
                    "-Iruntime/upstream/bearssl/src", "-o", PEER, *PEER_SRCS],
                   check=True, cwd=ROOT)
    return PEER


def start_peer(port, root, key, password, cut=None):
    args = [peer_binary(), "--port", str(port), "--user", ACCOUNT, "--password", password,
            "--key", key, "--root", root]

    if cut is not None:
        args += ["--cut-after", str(cut)]

    p = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    line = p.stdout.readline().split()

    if len(line) != 3 or line[0] != "ready":
        p.kill()
        raise RuntimeError("the SFTP peer did not start on %d: %r" % (port, line))

    return p, line[2]


def stop(p):
    """A peer stopped by SIGTERM, as `ftppeer.py` asks, so it removes the
    scratch folder its certificate is in; SIGKILL left it behind, and the
    gate counted it (`LEFT BEHIND`)."""
    p.terminate()
    try:
        p.wait(timeout=5)
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()


def start_ftp(root, password, tls="none", more=()):
    """The FTP peer on a port of its own: the process and its port."""
    args = [sys.executable, FTPPEER, "--port", "0", "--root", root, "--user", ACCOUNT,
            "--password", password, "--tls", tls, *more]
    p = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    line = p.stdout.readline().split()

    if len(line) != 2 or line[0] != "ready":
        p.kill()
        raise RuntimeError("the FTP peer did not start: %r" % line)

    return p, int(line[1])


def every_byte(n):
    return (bytes(range(256)) * (n // 256 + 1))[:n]


def sha(b):
    return hashlib.sha256(b).hexdigest()


# A connection asked for and waited on; `TAG STATE state | why`.
CONNECT = r'''
local hz = fs.read("/Devices/cpu").counter_hz
local tick = sys.info().tick_hz
local A = "@ADDR@"
local ok, why
if "@PROBE@" == "yes" then ok, why = fs.share_probe(A) else
  ok, why = fs.share_connect(A, "", "@USER@", "@PW@") end
if not ok then print("@TAG@" .. " STATE start | " .. tostring(why)) return end
local t = sys.ticks()
local st, wh = "none", ""
while sys.ticks() - t < 20 * hz do
  for _, s in ipairs(fs.share_status() or {}) do
    if s.address == A then st, wh = s.state, s.why end
  end
  if st ~= "asking" and st ~= "none" then break end
  sys.sleep(math.max(1, tick // 10))
end
print("@TAG@" .. " STATE " .. st .. " | " .. wh)
'''

# A sign-in expecting a key, given in hex; `TAG STATE state | why`.
KEYED = r'''
local hz = fs.read("/Devices/cpu").counter_hz
local tick = sys.info().tick_hz
local A = "@ADDR@"
local key = ("@KEY@"):gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
local ok, why = fs.share_connect(A, "", "@USER@", "@PW@", false, key)
if not ok then print("@TAG@" .. " STATE start | " .. tostring(why)) return end
local t = sys.ticks()
local st, wh = "none", ""
while sys.ticks() - t < 20 * hz do
  for _, s in ipairs(fs.share_status() or {}) do
    if s.address == A then st, wh = s.state, s.why end
  end
  if st ~= "asking" and st ~= "none" and st ~= "answered" then break end
  sys.sleep(math.max(1, tick // 10))
end
print("@TAG@" .. " STATE " .. st .. " | " .. wh)
'''

# What a server said of itself after a probe: KEY's answer.
KEY = r'''
local k, why = fs.share_key("@ADDR@")
if not k then print("@TAG@" .. " KEY none | " .. tostring(why)) return end
local hex = (k.key:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
print("@TAG@" .. " KEY " .. k.algorithm .. " " .. k.fingerprint .. " " .. hex)
'''

LETGO = r'''
for _, a in ipairs({ @ADDRS@ }) do fs.share_disconnect(a) end
print("TR" .. "LETGO done")
'''

# Connected again by the file server itself, after the connection was cut.
BACK = r'''
local hz = fs.read("/Devices/cpu").counter_hz
local tick = sys.info().tick_hz
local A = "@ADDR@"
local t = sys.ticks()
local st = "none"
while sys.ticks() - t < 30 * hz do
  for _, s in ipairs(fs.share_status() or {}) do
    if s.address == A then st = s.state end
  end
  if st == "connected" then break end
  sys.sleep(math.max(1, tick // 10))
end
print("TR" .. "BACK " .. st)
'''

FILES = r'''
local crypto = use("/Kosmos/Kits/crypto")
local regions = use("/Kosmos/Libraries/regions.lua")
local D = "@DIR@"
print("TR" .. "NETWORK " .. table.concat(fs.list("/Network") or {}, ","))
print("TR" .. "LIST " .. table.concat(fs.list(D) or {}, ","))
local a = fs.getattr(D .. "/bytes.bin") or {}
print("TR" .. "ATTR " .. tostring(a.kind) .. " " .. tostring(a.size) .. " " .. tostring(a.modified))
local r = regions.make(@BYTES@)
local got, size = fs.read_into(D .. "/bytes.bin", r.cap, 0, @BYTES@)
print("TR" .. "READ " .. tostring(got) .. " " .. (got and crypto.sha256(r.at, got) or tostring(size)))
local got2 = fs.read_into(D .. "/bytes.bin", r.cap, 1000, 5000)
print("TR" .. "OFFSET " .. tostring(got2) .. " " .. (got2 and crypto.sha256(r.at, got2) or "none"))
regions.free(r)
local s = {} for i = 0, 255 do s[#s + 1] = string.char(i) end
local ok, e = fs.write(D .. "/from-kosmos.bin", table.concat(s):rep(@REP@))
print("TR" .. "WRITE " .. tostring(ok ~= nil) .. " " .. tostring(e))
local okm, em = fs.send(D .. "/made", { type = "mkdir" })
print("TR" .. "MKDIR " .. tostring(okm ~= nil) .. " " .. tostring(em))
local okr, er = fs.send(D .. "/from-kosmos.bin", { type = "rename", to = D .. "/made/moved.bin" })
print("TR" .. "RENAME " .. tostring(okr ~= nil) .. " " .. tostring(er))
local okd, ed = fs.send(D .. "/doomed.txt", { type = "delete" })
print("TR" .. "DELETE " .. tostring(okd ~= nil) .. " " .. tostring(ed))
local _, en = fs.read_into(D .. "/nothing-here", regions.unmapped(4096).cap, 0, 10)
print("TR" .. "MISSING " .. tostring(en))
print("TR" .. "AFTER " .. table.concat(fs.list(D) or {}, ","))
'''

SPEC = r'''
fs.write("/Home/before.bin", "an older file of that name")
fs.write("@FILE@", { copies = { @COPIES@ }, answer = "@ANSWER@" })
print("TR" .. "SPEC written")
'''

STATE = r'''
local s = fs.read("@FILE@.state") or {}
print("TR" .. "JOB " .. tostring(s.state) .. " " .. tostring(s.files_done) .. "/" ..
  tostring(s.files) .. " " .. tostring(s.bytes_done) .. "/" .. tostring(s.bytes) ..
  " " .. tostring(s.why))
for _, it in ipairs(s.items or {}) do
  print("TR" .. "ITEM " .. tostring(it.state) .. " " .. tostring(it.to) .. " " ..
    tostring(it.resumed) .. " " .. tostring(it.why))
end
for _, x in ipairs(s.asking or {}) do print("TR" .. "ASK " .. x) end
'''

ANSWER = r'''
fs.write("@FILE@.answers", { rest = "replace" })
print("TR" .. "ANSWERED")
'''

SUMS = r'''
local crypto = use("/Kosmos/Kits/crypto")
local regions = use("/Kosmos/Libraries/regions.lua")
for _, p in ipairs({ @PATHS@ }) do
  local a = fs.getattr(p)
  if not a then print("TR" .. "SUM " .. p .. " none") else
    local r = regions.make(math.max(a.size, 1))
    local got = fs.read_into(p, r.cap, 0, a.size)
    print("TR" .. "SUM " .. p .. " " .. tostring(got) .. " " ..
      (got and crypto.sha256(r.at, got) or "unread"))
    regions.free(r)
  end
end
local part = fs.getattr("@PART@")
print("TR" .. "PART " .. tostring(part and part.size))
'''


def fill(text, **values):
    for k, v in values.items():
        text = text.replace("@%s@" % k, str(v))
    return text


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"

    if "--window" in sys.argv:
        return window_main(image)

    if not os.path.exists("/usr/libexec/sftp-server"):
        print("SKIP: no /usr/libexec/sftp-server on this Mac")
        return 0

    import run_screenshot as R
    import run_share

    x86 = R.machine(image) == "x86_64"
    port = 4620 if x86 else 4610
    cut_port = port + 1
    password = sha(os.urandom(16))[:20]

    root = os.path.realpath(scratch.directory("transfer-root"))
    key = os.path.join(scratch.directory("transfer-key"), "host.key")
    data = every_byte(300 * 1024 + 77)
    big = os.urandom(BIG)
    tree_a = os.urandom(1500 * 1024)
    tree_b = b"a small file in a folder in a folder\n"

    with open(os.path.join(root, "bytes.bin"), "wb") as f:
        f.write(data)
    with open(os.path.join(root, "big.bin"), "wb") as f:
        f.write(big)
    with open(os.path.join(root, "doomed.txt"), "w") as f:
        f.write("deleted from Kosmos\n")
    os.makedirs(os.path.join(root, "tree", "inner"))
    with open(os.path.join(root, "tree", "a.bin"), "wb") as f:
        f.write(tree_a)
    with open(os.path.join(root, "tree", "inner", "b.txt"), "wb") as f:
        f.write(tree_b)

    stamp = int(os.stat(os.path.join(root, "bytes.bin")).st_mtime)
    rep = 800

    main_peer, fingerprint = start_peer(port, root, key, password)
    cut_peer, _ = start_peer(cut_port, root, key, password, cut=CUT)
    addr = "sftp://10.0.2.2:%d" % port
    cut_addr = "sftp://10.0.2.2:%d" % cut_port
    there = "/Network/10.0.2.2" + root
    cut_there = there               # the first let go of: no other of that name

    peers = []
    guest = run_share.guest_on_network(R, image, 150)
    said, took, fails = {}, {}, []
    run = run_share.runner(guest, said, took)
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(complaint)

    def line(key, tag):
        text = said.get(key, "")
        at = text.find(tag)
        return text[at + len(tag):].split("\n", 1)[0].strip() if at >= 0 else None

    def program(name, text, key=None):
        run_share.written(guest, R, name, text, run)
        return run(key or name, "/Temporary/%s.lua" % name)

    def job(name, copies, answer, background=False):
        program("spec" + name, fill(SPEC, FILE="/Temporary/job" + name,
                                    COPIES=copies, ANSWER=answer))
        if background:
            guest.type("cp --job /Temporary/job%s &" % name)
            return
        run("job" + name, "cp --job /Temporary/job" + name)

    def state(name):
        out = program("state" + name, fill(STATE, FILE="/Temporary/job" + name))
        return out

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        # A probe: the key proved, nothing asked.
        program("probe", fill(CONNECT, ADDR=addr, PROBE="yes", USER="", PW="", TAG="TRP"))
        st = line("probe", "TRP STATE")
        check(st is not None and st.startswith("answered"),
              "a probe was not answered: %r" % st)

        program("wrong", fill(CONNECT, ADDR=addr, PROBE="no", USER=ACCOUNT, PW="not-it",
                              TAG="TRW"))
        st = line("wrong", "TRW STATE")
        check(st is not None and st.startswith("refused") and "refused the account" in st,
              "a wrong password was not refused as that: %r" % st)

        program("connect", fill(CONNECT, ADDR=addr, PROBE="no", USER=ACCOUNT, PW=password,
                                TAG="TRC"))
        st = line("connect", "TRC STATE")
        check(st is not None and st.startswith("connected"),
              "the server was not signed into: %r" % st)

        # Read and written (T3, T4).
        program("files", fill(FILES, DIR=there, BYTES=len(data), REP=rep))
        net = line("files", "TRNETWORK") or ""
        check("10.0.2.2" in net.split(","), "/Network does not list the server: %r" % net)
        listed = line("files", "TRLIST") or ""
        check(set(["big.bin", "bytes.bin", "doomed.txt", "tree"]) <= set(listed.split(",")),
              "the folder's listing is not the Mac's: %r" % listed)
        attr = (line("files", "TRATTR") or "").split()
        check(attr[:2] == ["file", str(len(data))] and len(attr) > 2
              and attr[2] == str(stamp),
              "a file's facts are not the Mac's (file %d %d): %r" % (len(data), stamp, attr))
        check(line("files", "TRREAD") == "%d %s" % (len(data), sha(data)),
              "every byte value was not read back: %r" % line("files", "TRREAD"))
        check(line("files", "TROFFSET") == "5000 %s" % sha(data[1000:6000]),
              "a read from an offset was wrong: %r" % line("files", "TROFFSET"))
        check((line("files", "TRWRITE") or "").startswith("true"),
              "a write was refused: %r" % line("files", "TRWRITE"))
        check((line("files", "TRMKDIR") or "").startswith("true"),
              "a folder was not made: %r" % line("files", "TRMKDIR"))
        check((line("files", "TRRENAME") or "").startswith("true"),
              "a rename was refused: %r" % line("files", "TRRENAME"))
        check((line("files", "TRDELETE") or "").startswith("true"),
              "a delete was refused: %r" % line("files", "TRDELETE"))
        check("no such file" in (line("files", "TRMISSING") or ""),
              "a missing file was not said as that: %r" % line("files", "TRMISSING"))
        moved = os.path.join(root, "made", "moved.bin")
        written = open(moved, "rb").read() if os.path.exists(moved) else b""
        check(written == bytes(range(256)) * rep,
              "the written file is not on the Mac, renamed into the folder (%d bytes)"
              % len(written))
        check(not os.path.exists(os.path.join(root, "doomed.txt")),
              "the deleted file is still on the Mac")
        check(not os.path.exists(os.path.join(root, "from-kosmos.bin")),
              "the renamed file is still where it was")

        # The copy job (T5), down: a folder and a file whose name is taken.
        copies = ('{ from = "%s/tree", to = "/Home/tree" }, '
                  '{ from = "%s/bytes.bin", to = "/Home/before.bin" }' % (there, there))
        mark = len(guest.seen)
        job("down", copies, "ask", background=True)
        asked = False

        for _ in range(60):
            out = state("down")
            if "TRASK /Home/before.bin" in out:
                asked = True
                break
            time.sleep(0.5)

        check(asked, "a name already there was not asked about")
        out = state("down")
        check("TRITEM done /Home/tree/a.bin" in out,
              "the rest did not go on while a name was asked about: %r" % out)
        program("answer", fill(ANSWER, FILE="/Temporary/jobdown"))
        guest.wait_for_line("(cp) ended, code", "the job ended", since=mark)
        out = state("down")
        check("TRJOB done 3/3" in out, "the job down did not finish: %r" % out)
        program("sumsdown", fill(SUMS, PATHS='"/Home/tree/a.bin", "/Home/tree/inner/b.txt", '
                                 '"/Home/before.bin"', PART="/Home/before.bin.part"))
        sums = said["sumsdown"]
        check("TRSUM /Home/tree/a.bin %d %s" % (len(tree_a), sha(tree_a)) in sums,
              "a file in the folder was not copied down whole")
        check("TRSUM /Home/tree/inner/b.txt %d %s" % (len(tree_b), sha(tree_b)) in sums,
              "a file in the inner folder was not copied down whole")
        check("TRSUM /Home/before.bin %d %s" % (len(data), sha(data)) in sums,
              "the name answered \"replace\" was not replaced")
        check("TRPART nil" in sums, "a .part was left behind")

        # Up: the folder copied to the server.
        job("up", '{ from = "/Home/tree", to = "%s/up" }' % there, "skip")
        out = state("up")
        check("TRJOB done 2/2" in out, "the job up did not finish: %r" % out)
        up_a = os.path.join(root, "up", "a.bin")
        check(os.path.exists(up_a) and open(up_a, "rb").read() == tree_a,
              "the folder copied up is not on the Mac whole")
        check(not os.path.exists(up_a + ".part"), "a .part was left on the server")

        # Resumed: the second server drops each connection after 2 MB.
        program("letgo", 'print("TR" .. "LETGO " .. tostring(fs.share_disconnect("%s")))'
                % addr)
        program("cut", fill(CONNECT, ADDR=cut_addr, PROBE="no", USER=ACCOUNT, PW=password,
                            TAG="TRX"))
        st = line("cut", "TRX STATE")
        check(st is not None and st.startswith("connected"),
              "the second server was not signed into: %r" % st)
        copies = '{ from = "%s/big.bin", to = "/Home/big.bin" }' % cut_there
        job("cut", copies, "ask")
        out = state("cut")
        check("TRJOB failed" in out, "a copy cut in the middle did not fail: %r" % out)
        program("sumscut", fill(SUMS, PATHS='"/Home/big.bin"', PART="/Home/big.bin.part"))
        check("TRPART 1048576" in said["sumscut"],
              "the cut copy did not leave a .part of its first megabyte: %r"
              % line("sumscut", "TRPART"))
        program("back", fill(BACK, ADDR=cut_addr))
        check(line("back", "TRBACK") == "connected",
              "the server was not signed into again by itself: %r" % line("back", "TRBACK"))
        job("again", copies, "ask")
        out = state("again")
        check("TRJOB done 1/1" in out, "the job run again did not finish: %r" % out)
        check("TRITEM done /Home/big.bin 1048576" in out,
              "the job did not go on from the .part's end: %r" % out)
        program("sumsagain", fill(SUMS, PATHS='"/Home/big.bin"', PART="/Home/big.bin.part"))
        check("TRSUM /Home/big.bin %d %s" % (len(big), sha(big)) in said["sumsagain"],
              "the resumed file is not the Mac's bytes")
        check("TRPART nil" in said["sumsagain"], "the .part was left after the rename")

        # FTP (T7): a folder of its own, served in the clear.
        program("letsftp", fill(LETGO, ADDRS='"%s", "%s"' % (addr, cut_addr)))
        ftp_root = os.path.realpath(scratch.directory("transfer-ftp-root"))
        with open(os.path.join(ftp_root, "bytes.bin"), "wb") as f:
            f.write(data)
        with open(os.path.join(ftp_root, "doomed.txt"), "w") as f:
            f.write("deleted from Kosmos\n")
        ftp_stamp = int(os.stat(os.path.join(ftp_root, "bytes.bin")).st_mtime)
        ftp_peer, ftp_port = start_ftp(ftp_root, password)
        peers.append(ftp_peer)
        ftp_addr = "ftp://10.0.2.2:%d" % ftp_port

        program("ftpprobe", fill(CONNECT, ADDR=ftp_addr, PROBE="yes", USER="", PW="",
                                 TAG="TFP"))
        st = line("ftpprobe", "TFP STATE")
        check(st is not None and st.startswith("answered"),
              "an FTP server's probe was not answered: %r" % st)
        program("ftpkey", fill(KEY, ADDR=ftp_addr, TAG="TFK"))
        k = (line("ftpkey", "TFK KEY") or "").split()
        check(k[:1] == ["none"], "a server with no TLS was not said to have none: %r" % k)

        program("ftpwrong", fill(CONNECT, ADDR=ftp_addr, PROBE="no", USER=ACCOUNT,
                                 PW="not-it", TAG="TFW"))
        st = line("ftpwrong", "TFW STATE")
        check(st is not None and st.startswith("refused") and "530" in st,
              "a wrong FTP password was not refused in the server's words: %r" % st)

        program("ftpconnect", fill(CONNECT, ADDR=ftp_addr, PROBE="no", USER=ACCOUNT,
                                   PW=password, TAG="TFC"))
        st = line("ftpconnect", "TFC STATE")
        check(st is not None and st.startswith("connected"),
              "the FTP server was not signed into: %r" % st)

        ftp_there = "/Network/10.0.2.2"
        program("ftpfiles", fill(FILES, DIR=ftp_there, BYTES=len(data), REP=rep))
        net = line("ftpfiles", "TRNETWORK") or ""
        check("10.0.2.2" in net.split(","), "/Network does not list the FTP server: %r" % net)
        listed = line("ftpfiles", "TRLIST") or ""
        check(set(["bytes.bin", "doomed.txt"]) <= set(listed.split(",")),
              "the FTP folder's listing is not the Mac's: %r" % listed)
        attr = (line("ftpfiles", "TRATTR") or "").split()
        check(attr[:2] == ["file", str(len(data))] and len(attr) > 2
              and attr[2] == str(ftp_stamp),
              "an FTP file's facts are not the Mac's (file %d %d): %r"
              % (len(data), ftp_stamp, attr))
        check(line("ftpfiles", "TRREAD") == "%d %s" % (len(data), sha(data)),
              "every byte value was not read back by FTP: %r" % line("ftpfiles", "TRREAD"))
        check(line("ftpfiles", "TROFFSET") == "5000 %s" % sha(data[1000:6000]),
              "an FTP read from an offset was wrong: %r" % line("ftpfiles", "TROFFSET"))
        for what in ("WRITE", "MKDIR", "RENAME", "DELETE"):
            check((line("ftpfiles", "TR" + what) or "").startswith("true"),
                  "FTP %s was refused: %r" % (what.lower(), line("ftpfiles", "TR" + what)))
        check("no such file" in (line("ftpfiles", "TRMISSING") or ""),
              "a missing FTP file was not said as that: %r" % line("ftpfiles", "TRMISSING"))
        moved = os.path.join(ftp_root, "made", "moved.bin")
        written = open(moved, "rb").read() if os.path.exists(moved) else b""
        check(written == bytes(range(256)) * rep,
              "the file written by FTP is not on the Mac, renamed (%d bytes)" % len(written))
        check(not os.path.exists(os.path.join(ftp_root, "doomed.txt")),
              "the file deleted by FTP is still on the Mac")

        job("ftp", '{ from = "%s/bytes.bin", to = "/Home/ftp-bytes.bin" }' % ftp_there, "ask")
        out = state("ftp")
        check("TRJOB done 1/1" in out, "the copy job by FTP did not finish: %r" % out)
        program("sumsftp", fill(SUMS, PATHS='"/Home/ftp-bytes.bin"',
                                PART="/Home/ftp-bytes.bin.part"))
        check("TRSUM /Home/ftp-bytes.bin %d %s" % (len(data), sha(data)) in said["sumsftp"],
              "the file copied down by FTP is not the Mac's bytes")

        # Explicit FTPS: AUTH TLS required, the certificate's key pinned.
        program("letftp", fill(LETGO, ADDRS='"%s"' % ftp_addr))
        tls_peer, tls_port = start_ftp(ftp_root, password, "explicit", ["--require-tls"])
        peers.append(tls_peer)
        tls_addr = "ftps://10.0.2.2:%d" % tls_port

        program("tlsprobe", fill(CONNECT, ADDR=tls_addr, PROBE="yes", USER="", PW="",
                                 TAG="TSP"))
        st = line("tlsprobe", "TSP STATE")
        check(st is not None and st.startswith("answered"),
              "an FTPS server's probe was not answered: %r" % st)
        program("tlskey", fill(KEY, ADDR=tls_addr, TAG="TSK"))
        k = (line("tlskey", "TSK KEY") or "").split()
        check(len(k) == 3 and k[0] == "tls" and k[1].startswith("SHA256:") and len(k[2]) == 64,
              "an FTPS server's key was not shown: %r" % k)
        good = k[2] if len(k) == 3 else "00" * 32
        bad = ("%02x" % (int(good[:2], 16) ^ 1)) + good[2:]

        program("tlswrong", fill(KEYED, ADDR=tls_addr, KEY=bad, USER=ACCOUNT, PW=password,
                                 TAG="TSW"))
        st = line("tlswrong", "TSW STATE")
        check(st is not None and st.startswith("refused") and "is not the server it was" in st,
              "an FTPS server showing another key was not refused: %r" % st)

        program("tlsconnect", fill(KEYED, ADDR=tls_addr, KEY=good, USER=ACCOUNT, PW=password,
                                   TAG="TSC"))
        st = line("tlsconnect", "TSC STATE")
        check(st is not None and st.startswith("connected"),
              "the FTPS server was not signed into with its key: %r" % st)
        program("sumstls", fill(SUMS, PATHS='"%s/bytes.bin"' % ftp_there, PART="/Home/none"))
        check("TRSUM %s/bytes.bin %d %s" % (ftp_there, len(data), sha(data)) in said["sumstls"],
              "a file read by FTPS is not the Mac's bytes: %r" % said["sumstls"][-400:])

    except Exception as e:                      # noqa: BLE001
        fails.append("%s: %s" % (type(e).__name__, e))
    finally:
        guest.close()
        stop(main_peer)
        stop(cut_peer)
        for p in peers:
            stop(p)

    if fails:
        print("FAIL: %d of %d checks on Transfer (key %s):\n  %s"
              % (len(fails), checks, fingerprint, "\n  ".join(fails)))
        return 1

    print("PASS: %d checks on Transfer (an SFTP server probed, a wrong password refused, "
          "signed in and listed in /Network; every byte value read, written, a folder "
          "made, a rename, a delete; a copy job down with a name asked about and "
          "replaced, and up; a copy cut in the middle resumed from its .part; the same "
          "by FTP, and explicit FTPS with its certificate's key pinned)" % checks)
    return 0


# What every window step starts with: Transfer, found by its name.
PRELUDE = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local tr, why = auto.app("Transfer")

if not tr then print("TW FAIL the window: " .. tostring(why)) return end

local function try(what, ok, no)
  print((ok and "TW ok " or "TW FAIL ") .. what .. (ok and "" or (": " .. tostring(no))))
  return ok
end

-- A list's rows chosen by their names, as a press on each would.
local function choose(list, names)
  local c, no = tr:find("list/" .. list)
  if not c then return nil, no end
  return fs.send(tr.path .. "/controls/" .. c.address, { type = "write", value = names })
end
'''

# A copy's buttons, among the window's controls as published now.
ROWS = r'''
local function has(label)
  for _, c in ipairs(tr:controls() or {}) do
    if c.address == "button/" .. label then return true end
  end
  return false
end
'''

# The same, for Connect to Server's window.
CONNECT_PRELUDE = PRELUDE.replace('auto.app("Transfer")', 'auto.app("Connect to Server")')


def open_connect(session, address):
    """Connect to Server opened with an address, as Tracker's Network group
    opens it (`tracker.lua`, `open_connect`)."""
    session.put(('local r = fs.send("/Running/wm", { type = "launch", program = "connect", '
                 'args = "%s" })\nprint("OPEN " .. tostring(r and r.ok))\n' % address).encode(),
                "/Temporary/open.lua")
    session.run("/Temporary/open.lua")


def window_main(image):
    """Transfer, the window (T6), driven by its controls' names."""
    import random
    import run_servers as S
    import kosmos_telnet                                    # noqa: F401 - S.connect's

    password = sha(os.urandom(16))[:20]
    ftp_root = os.path.realpath(scratch.directory("transfer-window-root"))
    down = every_byte(90 * 1024 + 5)
    up = os.urandom(70 * 1024)

    with open(os.path.join(ftp_root, "bytes.bin"), "wb") as f:
        f.write(down)

    peer, port = start_ftp(ftp_root, password)
    addr = "ftp://10.0.2.2:%d" % port
    tls_peer, tls_port = start_ftp(ftp_root, password, "explicit", ["--require-tls"])
    tls_addr = "ftps://10.0.2.2:%d" % tls_port
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    session = None
    checks, fails = 0, []

    def check(ok, what, detail=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + (("\n" + detail[-1500:]) if detail else ""))

    def step(name, body, prelude=PRELUDE):
        session.put((prelude + body).encode(), "/Temporary/tw-step.lua")
        text = session.run("/Temporary/tw-step.lua").decode(errors="replace")
        bad = [l for l in text.splitlines() if l.startswith("TW FAIL")]
        check(not bad, "%s: %s" % (name, "; ".join(bad)), text)
        return text

    def logged(text, mark, seconds, what):
        """`text` in the log after `mark`, within the guest's own patience
        (`seconds` says what this step expects, for the reader)."""
        try:
            guest.wait_for(text, what, since=mark)
            return True
        except Exception:                       # noqa: BLE001
            check(False, what, guest.seen[mark:])
            return False

    try:
        guest.wait_for("net: an address from DHCP", "a lease")
        guest.wait_for("wm: window", "the desktop")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(up, "/Home/up.bin")
        session.put(up, "/Home/row.bin")          # for the row's buttons

        mark = len(guest.seen)
        session.put(b'local r = fs.send("/Running/wm", { type = "launch", '
                    b'program = "/Kosmos/Apps/transfer.lua" })\n'
                    b'print("OPEN " .. tostring(r and r.ok))\n', "/Temporary/open.lua")
        session.run("/Temporary/open.lua")
        guest.wait_for("wm: window Transfer at", "Transfer's window", since=mark)
        logged("transfer: This computer: /Home, ", mark, 30, "this computer's side did not list /Home")
        time.sleep(1)

        # Connect: the address as typed, and the server said to have no TLS.
        mark = len(guest.seen)
        step("Connect...", r'''
try("Connect...", tr:press("menu/more/Connect to Server\u{2026}"))
try("Address", tr:type("Address", "%s"))
try("User", tr:type("User", "%s"))
try("Password", tr:type("Password", "%s"))
try("Name", tr:type("Name", "MacFTP"))
try("Save this server", tr:set("Save this server", true))
try("Connect", tr:press("button/Connect"))
''' % (addr, ACCOUNT, password))
        logged("transfer: %s offers no encryption" % addr, mark, 40,
               "the server with no TLS was not said to have none")
        step("Connect Without Encryption",
             'try("Connect Without Encryption", tr:press("Connect Without Encryption"))\n')
        logged("transfer: connected to %s as %s by FTP, not encrypted, in /Network/10.0.2.2"
               % (addr, ACCOUNT), mark, 40, "the FTP server was not signed into")
        logged("transfer: Server: /Network/10.0.2.2, ", mark, 30,
               "the server's side did not list its folder")
        logged("transfer: server MacFTP saved", mark, 5, "the server was not saved")

        try:
            host = session.get("/Home/Settings/Hosts/MacFTP").decode(errors="replace")
        except IOError as e:
            host = "(%s)" % e
        check("10.0.2.2" in host and str(port) in host and password not in host,
              "the saved host is not the server, or holds the password: %r" % host)
        check(re.search(r'protocol\s*=\s*"ftp"', host) is not None,
              "the saved host's protocol is not in its file: %r" % host)

        # Download: a file chosen on the server's side.
        mark = len(guest.seen)
        step("Download", '''
try("bytes.bin chosen", choose("Server", "bytes.bin"))
try("Download", tr:press("button/Download"))
''')
        logged("transfer: bytes.bin done: 1 of 1 files", mark, 60, "the download did not finish")
        try:
            got = session.get("/Home/bytes.bin")
        except IOError:
            got = b""
        check(got == down, "the file downloaded is not the server's bytes (%d bytes)" % len(got))

        # Upload: a file chosen on this computer's side.
        mark = len(guest.seen)
        step("Upload", '''
try("up.bin chosen", choose("This computer", "up.bin"))
try("Upload", tr:press("button/Upload"))
''')
        logged("transfer: up.bin done: 1 of 1 files", mark, 60, "the upload did not finish")
        there = os.path.join(ftp_root, "up.bin")
        check(os.path.exists(there) and open(there, "rb").read() == up,
              "the file uploaded is not on the Mac whole")

        # The same again: asked about, and both kept.
        mark = len(guest.seen)
        step("Upload again", '''
try("up.bin chosen", choose("This computer", "up.bin"))
try("Upload", tr:press("button/Upload"))
''')
        logged("transfer: /Network/10.0.2.2/up.bin is there already: asked", mark, 60,
               "a name already there was not asked about")
        step("Keep Both", 'try("Keep Both", tr:press("Keep Both"))\n')
        logged("transfer: up.bin done: 1 of 1 files", mark, 60,
               "the upload kept beside the first did not finish")
        both = os.path.join(ftp_root, "up 2.bin")
        check(os.path.exists(both) and open(both, "rb").read() == up
              and open(there, "rb").read() == up,
              "Keep Both did not leave both files on the Mac: %r" % sorted(os.listdir(ftp_root)))

        said = step("status", 'print("TW STATUS " .. tostring(tr:read("Transfer status")))\n')
        check("copies bytes.bin: done, up.bin: done, up.bin: done" in said,
              "the copies are not all done: %r" % said[-400:])

        # A copy's own buttons: held, waiting, stopped, resumed, done.
        mark = len(guest.seen)
        said = step("row buttons, waiting", ROWS + '''
try("Pause All", tr:press("button/Pause All"))
try("row.bin chosen", choose("This computer", "row.bin"))
try("Upload", tr:press("button/Upload"))
try("a waiting row offers Stop", has("Stop row.bin"))
try("and not Pause", not has("Pause row.bin"))
try("Stop row.bin", tr:press("Stop row.bin"))
try("a stopped row offers Resume", has("Resume row.bin"))
try("and Remove", has("Remove row.bin"))
try("and not Stop", not has("Stop row.bin"))
print("TW STATUS " .. tostring(tr:read("Transfer status")))
try("Resume All", tr:press("button/Resume All"))
try("Resume row.bin", tr:press("Resume row.bin"))
''')
        check("row.bin: stopped" in said, "Stop on a waiting row did not stop it: %r" % said[-400:])
        logged("transfer: row.bin stopped", mark, 5, "the row's Stop was not the copy stopped")
        logged("transfer: row.bin resumed", mark, 5, "the row's Resume was not the copy resumed")
        logged("transfer: row.bin done: 1 of 1 files", mark, 60,
               "the copy resumed by its row's button did not finish")
        step("row buttons, done", ROWS + '''
try("a done row offers Show", has("Show row.bin"))
try("and not Resume", not has("Resume row.bin"))
''')
        row = os.path.join(ftp_root, "row.bin")
        check(os.path.exists(row) and open(row, "rb").read() == up,
              "the copy resumed by its row's button is not on the Mac whole")

        mark = len(guest.seen)
        # Disconnect and Connect to Server are in the dots since the header
        # was drawn to the guidelines (`hig.md` 4, 4 December 2026).
        step("Disconnect", 'try("Disconnect", tr:press("menu/more/Disconnect"))\n')
        logged("transfer: let go of %s" % addr, mark, 20, "the server was not let go of")

        # Connect to Server, as Tracker opens it, with an ftps:// address.
        mark = len(guest.seen)
        open_connect(session, tls_addr)
        guest.wait_for("wm: window Connect to Server at", "Connect to Server's window",
                       since=mark)
        logged("connect: newkey: %s answered - FTPS" % tls_addr, mark, 40,
               "Connect to Server did not say the FTPS server's key is new")
        step("Connect to Server", '''
try("Name", tr:type("Name", "%s"))
try("Password", tr:type("Password", "%s"))
try("Connect", tr:press("button/Connect"))
''' % (ACCOUNT, password), CONNECT_PRELUDE)
        logged("connect: the key of ftps://10.0.2.2:%d kept" % tls_port, mark, 20,
               "Connect to Server did not keep the server's key")
        if logged(" opened in Tracker", mark, 40, "the FTPS server was not opened in Tracker"):
            place = re.search(r"connect: (/Network/[^\r\n]+) opened in Tracker",
                              guest.seen[mark:])
            place = place.group(1) if place else "/Network/10.0.2.2"
            listed = step("the FTPS server's place",
                          'local out = {}\n'
                          'for _, e in ipairs(fs.list("%s") or {}) do\n'
                          '  out[#out + 1] = tostring(type(e) == "table" and e.name or e)\n'
                          'end\n'
                          'print("TW LISTED " .. table.concat(out, "|"))\n' % place)
            check("bytes.bin" in listed, "%s does not list the server's file: %r"
                  % (place, listed[-400:]))
        logged("connect: done: Connected - ", mark, 10, "Connect to Server did not say it connected")
        try:
            known = session.get("/Home/Settings/SSH/known_hosts").decode(errors="replace")
        except IOError as e:
            known = "(%s)" % e
        check(re.search(r"^ftps://10\.0\.2\.2:%d [0-9a-f]{64}$" % tls_port, known, re.M),
              "the certificate's key is not in known_hosts by its name: %r" % known)
        step("let go of the FTPS server",
             'print("TW BYE " .. tostring(fs.share_disconnect("%s")))\n' % tls_addr)

        # An ftp:// address: said to cross unencrypted before the password,
        # once the window before it has closed itself.
        guest.wait_for("wm: closed Connect to Server", "the FTPS window closing itself",
                       since=mark)
        mark = len(guest.seen)
        open_connect(session, addr)
        guest.wait_for("wm: window Connect to Server at", "Connect to Server's window again",
                       since=mark)
        logged("connect: plain: %s answered - FTP, and it refused TLS" % addr, mark, 40,
               "Connect to Server did not say the FTP server is not encrypted")
        step("Cancel", 'try("Cancel", tr:press("Cancel"))\n', CONNECT_PRELUDE)
        logged("wm: closed Connect to Server", mark, 10, "Cancel did not close Connect to Server")

    except Exception as e:                      # noqa: BLE001
        fails.append("%s: %s" % (type(e).__name__, e))
    finally:
        guest.close()
        stop(peer)
        stop(tls_peer)

    if fails:
        print("FAIL: %d of %d checks on the Transfer window:\n  %s"
              % (len(fails), checks, "\n  ".join(fails)))
        return 1

    print("PASS: %d checks on the Transfer window (an FTP server said to have no "
          "encryption, connected and saved with its protocol and without its password; a "
          "download, an upload, an upload asked about and kept beside the first; a copy "
          "stopped and resumed by its row's buttons; Connect to Server taking ftps:// - a "
          "new key kept, signed in, opened in Tracker - and saying ftp:// is not "
          "encrypted)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
