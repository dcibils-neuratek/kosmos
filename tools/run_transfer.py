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

Not here, and why: a changed host key refused needs `share_connect` to
carry the expected key (`init.lua`), which `tools/test_netfs.c` checks
against the same peer meanwhile.

Usage: run_transfer.py IMAGE
"""

import hashlib
import os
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
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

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

    except Exception as e:                      # noqa: BLE001
        fails.append("%s: %s" % (type(e).__name__, e))
    finally:
        guest.close()
        main_peer.kill()
        cut_peer.kill()

    if fails:
        print("FAIL: %d of %d checks on Transfer (key %s):\n  %s"
              % (len(fails), checks, fingerprint, "\n  ".join(fails)))
        return 1

    print("PASS: %d checks on Transfer (an SFTP server probed, a wrong password refused, "
          "signed in and listed in /Network; every byte value read, written, a folder "
          "made, a rename, a delete; a copy job down with a name asked about and "
          "replaced, and up; a copy cut in the middle resumed from its .part)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
