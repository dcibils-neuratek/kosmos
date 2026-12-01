#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
Records what `vi`, `less` and `top` write to a terminal, for the VT Kit's
test (`tools/test_vt.c`). Each program runs on a pseudo-terminal of 24 rows
by 80 columns under TERM=xterm-256color, is sent a few keys, and what it
writes is kept in two files: `<name>.bin`, everything up to the key that
quits it, and `<name>-quit.bin`, the rest. The test replays the first and
checks the screen the program drew, then the second and checks the screen
it gave back.

Run from the repository's top: `python3 tools/vt/record.py`. Nothing here
answers the programs' queries, so `vi` waits out its own timeouts; that is
why each step sleeps rather than waiting for a byte.
"""
import fcntl, os, pty, select, struct, sys, tempfile, termios, time

ROWS, COLS = 24, 80
HERE = os.path.dirname(os.path.abspath(__file__))


def sample(dirname):
    lines = ["line %03d the quick brown fox jumps over the lazy dog" % i
             for i in range(1, 101)]
    lines[2] = "café ñandú 日本語 wide"
    with open(os.path.join(dirname, "sample.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def drain(fd, seconds):
    out, end = b"", time.time() + seconds
    while True:
        left = end - time.time()
        if left <= 0:
            return out
        r, _, _ = select.select([fd], [], [], left)
        if not r:
            return out
        try:
            chunk = os.read(fd, 65536)
        except OSError:
            return out
        if not chunk:
            return out
        out += chunk


def record(name, argv, keys, quit_key, cwd):
    env = {"TERM": "xterm-256color", "LANG": "en_US.UTF-8",
           "LC_ALL": "en_US.UTF-8", "HOME": cwd, "PATH": "/usr/bin:/bin",
           "LESSHISTFILE": "-", "LINES": str(ROWS), "COLUMNS": str(COLS)}
    pid, fd = pty.fork()
    if pid == 0:
        fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
        os.chdir(cwd)
        # `top` is shown only itself, so the recording names no other
        # program running on the machine that made it.
        argv = [a.replace("SELF", str(os.getpid())) for a in argv]
        os.execve(argv[0], argv, env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
    before = drain(fd, 2.0)
    for k in keys:
        os.write(fd, k)
        before += drain(fd, 1.0)
    os.write(fd, quit_key)
    after = drain(fd, 2.0)
    os.waitpid(pid, 0)
    for suffix, data in (("", before), ("-quit", after)):
        with open(os.path.join(HERE, name + suffix + ".bin"), "wb") as f:
            f.write(data)
    print("%s: %d + %d bytes" % (name, len(before), len(after)))


def main():
    cwd = tempfile.mkdtemp()
    sample(cwd)
    record("vi", ["/usr/bin/vim", "-u", "NONE", "-i", "NONE", "-N", "-n",
                  "sample.txt"], [b"jj", b"x"], b":q!\r", cwd)
    record("less", ["/usr/bin/less", "sample.txt"], [b" "], b"q", cwd)
    record("top", ["/usr/bin/top", "-s", "1", "-pid", "SELF"], [], b"q", cwd)


if __name__ == "__main__":
    sys.exit(main())
