#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Scratch space for a test, and the promise that it goes when the test does.

**Every temporary file and directory the tools make comes from here**, and
`test_scratch.py` refuses any other way of making one. On 19 September the
Mac's disk filled and `make prepush` died writing a stick: the suites had
left 1515 directories in the temporary directory, 19 GB, because each
`tempfile.mkdtemp` was a promise somebody had to remember to keep - and the
512 MB `/Home` test, which forgot, left 595 MB a run. Some tools removed
theirs in a `finally`, most did not, and nothing could tell the two apart.

So a process gets **one directory**, made the first time it asks, and
everything it makes lives under it: `directory(name)` for a working
directory, `path(name)` for a single file. The whole of it is removed when
the process exits - normally, by `sys.exit`, or by an exception that ends
it - which is the one moment every tool reaches without having to be told.

The directory's name is short on purpose. A QEMU monitor is a Unix socket
in it, and macOS refuses a socket path longer than 104 bytes; the
temporary directory's own path is 49 of them on this Mac. Which tool made a
directory is in the `made-by` file inside it, for whoever finds one left
behind - and `gate.py` looks, after every run, and fails the run if it does.
"""

import atexit
import os
import random
import shutil
import signal
import socket
import sys
import tempfile
import threading

PREFIX = "kosmos-"

_root = None

# Held while the directory is made: two threads asking at once - a suite
# that runs two machines side by side - made two, and one was left behind.
_lock = threading.Lock()


def _remove_root():
    if _root is not None:
        shutil.rmtree(_root, ignore_errors=True)


def _exit_on_terminate():
    """Turns SIGTERM into an ordinary exit, so the directory goes even when
    a run is stopped from outside. Python's default leaves it behind."""
    if (threading.current_thread() is threading.main_thread()
            and signal.getsignal(signal.SIGTERM) == signal.SIG_DFL):
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))


def root():
    """This process's scratch directory, made on first use."""
    global _root

    with _lock:
        if _root is None:
            made = tempfile.mkdtemp(prefix=PREFIX)

            with open(os.path.join(made, "made-by"), "w") as f:
                f.write(" ".join(sys.argv) + "\n")
                f.write("in " + os.getcwd() + "\n")

            _root = made
            atexit.register(_remove_root)
            _exit_on_terminate()

    return _root


def directory(name="work"):
    """A new, empty directory of its own inside this process's scratch."""
    return tempfile.mkdtemp(prefix=name + "-", dir=root())


def path(name):
    """Where a file called `name` goes in this process's scratch. Not made:
    the caller writes it, and the same name twice is the same file."""
    return os.path.join(root(), name)


_ports = {47701, 47702}         # netspeed_peer.py's, which may start later


def port():
    """A port of this computer that nothing has, for TCP or UDP, and a new
    one each time. Below 49152, where outgoing connections are not put."""
    while True:
        n = random.randint(20000, 49151)

        if n in _ports:
            continue

        try:
            for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
                with socket.socket(socket.AF_INET, kind) as s:
                    s.bind(("0.0.0.0", n))
        except OSError:
            continue

        _ports.add(n)
        return n


def disk(name, size):
    """An empty disk image of `size` bytes, as `path(name)`: sparse, so a
    64 MB disk costs what is written to it."""
    at = path(name)

    with open(at, "wb") as f:
        f.truncate(size)

    return at


def _made_by_lines(name, where=None):
    try:
        with open(os.path.join(where or tempfile.gettempdir(), name,
                               "made-by")) as f:
            return f.read().splitlines()
    except OSError:
        return []


def made_by(name, where=None):
    """What made a leftover called `name`, as its `made-by` file says."""
    lines = _made_by_lines(name, where)

    return lines[0].strip() if lines else None


def made_in(name, where=None):
    """The directory the process that made `name` ran in, or None for one
    that does not say. **A lane is a second checkout using the same
    temporary directory** (Diego, 7 December 2026: "Why do you keep testing
    full gates?"): its suites' directories appeared during the main
    session's runs and failed them as left behind, which read as reruns.
    So `gate.py` counts only what its own checkout made."""
    for line in _made_by_lines(name, where)[1:]:
        if line.startswith("in "):
            return line[3:].strip()

    return None


def temporary():
    """The temporary directory every process's scratch is made in."""
    return tempfile.gettempdir()


def leftovers(where=None):
    """The names in the temporary directory that look like this module's,
    for `gate.py` to compare before and after a run."""
    where = where or tempfile.gettempdir()

    try:
        return {n for n in os.listdir(where) if n.startswith(PREFIX)}
    except OSError:
        return set()
