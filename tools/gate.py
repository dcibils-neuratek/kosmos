#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""`make test`: every suite, side by side, in five to ten minutes.

Diego, 18 September 2026, after a gate that ran for forty: "i dont want 40
minutes tests any more, 5 to 10 minutes max from now on so make sure the
tests are built accordingly". **The same checks as ever, in less time -
never fewer checks to make the number** (`CLAUDE.md`).

Where the forty went was not the checks. Every suite ran after the one
before it, and each is its own QEMU with its own disk and its own sockets,
sharing nothing; the Mac has ten cores and the gate used about one. So:

  1. every image the suites boot is built first, with `-j`
     (`make gate-images`) - so no two suites build the same thing at once;
  2. the host checks and the QEMU suites start together, `--at-once` of them
     at a time, the longest first by what each took last time, each writing
     its own log in `build/gate/`;
  3. the two suites that were most of the forty - `run_x86.py`, some thirty
     machines one after another, and the display harness, some forty phases
     in one machine for each board - run in parts, each part a machine of
     its own (`--parts`, `--phases`).

A suite marked `alone` runs after the rest on a quiet machine, for a check
about timing that cannot share. Three do: x86's HDA sessions
(`x86-sound`), whose ring underran once with five other machines running
and passed alone; Groove under heavy load (`arm-synth-load`), whose audio
server was held off 38 ms inside the gate - longer than the device holds -
and 9 to 14 alone; and the Video app's sound with every core busy
(`x86-film-load`), for the same reason. Sound on the ARM board otherwise,
scheduling latency, the
idle desktop and the compositor's budget have all passed shared; a run
where one does not is the evidence for marking it.

The first run of this took 18:28 with the display harness whole; the second,
with the parts, 4:37 - the same 1,000-odd checks (`testing.md` 18.97).

Each line says a suite passed or failed and how long it took, as it
happens; the end says which were slowest, so the next thing to make faster
is a number rather than an opinion. A failed suite's log is kept whole, and
its last lines are printed with the path to the rest.

Usage: gate.py [--jobs N] [--at-once N] [--arm] [--all] [--only NAME,...]
"""

import argparse
import functools
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

import scratch

# **Homebrew's tools ahead of the system's** (3 December 2026). After a
# restart the Claude app's shell started with /usr/bin first, so `openssl`
# was macOS's LibreSSL 3.3, which has no `-not_before`, and every suite
# that makes certificates failed in its first second. The suites name
# their tools by name, so the order is set here, once, for all of them.
for _bin in ("/usr/local/bin", "/opt/homebrew/bin"):
    if os.path.isdir(_bin):
        _rest = [d for d in os.environ.get("PATH", "").split(os.pathsep) if d and d != _bin]
        os.environ["PATH"] = os.pathsep.join([_bin] + _rest)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOGS = os.path.join(ROOT, "build", "gate")

ARM = "build/kosmos.elf"
ARM_TEST = "build/test/kosmos.elf"
BENCH = "build/bench/kosmos.elf"
X86 = "build/x86_64/kosmos.elf"
X86_TEST = "build/x86_64-test/kosmos.elf"


class Suite:
    def __init__(self, name, cmd, alone=False, x86=False, watch=None):
        self.name = name
        self.cmd = cmd
        self.alone = alone          # measures time: run on a quiet machine
        self.x86 = x86              # needs the x86-64 cross compiler
        self.watch = watch          # a library's: run when one of these changed
        self.took = None
        self.cpu = None                 # seconds of the Mac's processors, `reap`
        self.code = None
        self.kept = None                # a failed log, where no run overwrites it
        self.log = os.path.join(LOGS, name + ".log")


#
# **A ported library's suite runs when what it stands on changed** (Diego,
# 13 November 2026, choosing it for the gate's budget: the suites alone had
# reached ten and a half minutes of ten cores). ICU, WTF, JavaScriptCore and
# W5's libraries are each held to their own tests, and those answer the same
# until the runtime under them, the toolchain, the library or its test
# changes - none of which the kernel, a server or an application touches.
#
# So each names what it stands on, `RUNTIME` and its own, and the gate keeps
# a fingerprint of those from the suite's last pass (`libraries.json`): the
# same fingerprint, and the suite is not run, and says so. What it stands on
# is read from git - the hash of every tracked file under those paths, and
# the bytes of any changed or untracked one - with the compilers' versions.
#
# **What it does not see, on purpose**: the Makefile, which changes with
# almost every commit, and the kernel and servers the guest runs on, which
# every other suite holds. `make test ALL=1` runs them all, naming one in
# `ONLY=` runs it, and `make prepush` runs them all before every push.
#
RUNTIME = ["runtime", "user/include", "user/init", "user/user.ld",
           "user/kits/kitenv.c", "user/kits/kitenv.h", "user/kits/storage",
           "user/kits/network", "tools/run_screenshot.py", "tools/scratch.py",
           "tools/llvm_vendor.py"]
# `tools/upstream.py` names every source these are built from - the
# release, its sum, and since W6a the overlay from WebKit's git - so a
# change there is a change to the library.
WEBKIT = ["tools/webkit_build.py", "tools/icu_build.py", "tools/upstream.py"]
W5 = ["tools/w5_build.py", "tools/upstream.py"]
LLVM = ["tools/llvm_build.py", "tools/upstream.py"]
# Mesa is configured for lavapipe, which stands on LLVM, and links W5's zlib.
# The 3D Kit's Vulkan renderer, linked into every Vulkan test image.
K3D_VK = ("user/kits/3d/k3d_vk.c", "user/kits/3d/k3d_vk.h", "user/kits/3d/k3d_mesh.vert",
          "user/kits/3d/k3d_mesh.frag", "user/kits/3d/k3d_sky.vert", "user/kits/3d/k3d_sky.frag",
          "user/kits/3d/k3d_terrain.c", "user/kits/3d/k3d_terrain.h",
          "user/kits/3d/k3d_island.c", "user/kits/3d/k3d_island.h",
          "user/kits/3d/k3d_ground.vert", "user/kits/3d/k3d_ground.frag")
MESA = ["tools/mesa_build.py", "tools/mesa_trial_ld.py"] + LLVM + W5
TOOLCHAIN = [["/opt/homebrew/opt/llvm/bin/clang", "--version"],
             ["x86_64-elf-gcc", "--version"], ["aarch64-elf-gcc", "--version"],
             ["qemu-system-x86_64", "--version"], ["qemu-system-aarch64", "--version"]]


LLM_HOST_WATCH = ["user/kits/llm", "tools/test_llm.c", "tools/eu_emu.c", "tools/eu_emu.h",
                 "user/include/utf8.h", "user/include/gpuproto.h",
                 # The reference's source and every answer it gave, by name:
                 # a watch is paths, not patterns.
                 *sorted("tools/" + f for f in os.listdir(os.path.dirname(os.path.abspath(__file__)))
                         if f.startswith("llm_reference")),
                 "tools/llmgpu_header.lua", "user/lib/llmgpu.lua",
                 "user/lib/kc.lua", "user/lib/eu.lua", "lua/upstream"]


def library(*own):
    return RUNTIME + list(own)


#
# **Every suite runs when what it stands on changed, and only then** (Diego,
# 14 November 2026: "why do we run the entire gate and rebuild all every
# time? cant we just be smart on what needs to be rebuilt and just run the
# gates that are specific?"). The libraries' suites above were the first
# half; this is the rest.
#
# A suite that names no `watch` stands on **the whole tree**, less three
# things: what is written about the system rather than the system - `docs/`,
# `book/`, `README.md` and `CLAUDE.md`, but for the pages the image carries
# (the Makefile's `IMAGE_DOCS`) - and the paths that only a library's suite stands on: its
# test kit and its `run_*.py`, which no system image links or runs. So a
# change nothing claims runs everything, which is the safe way round; a
# change to the documents runs nothing; and a change to `formattest` runs
# the two suites that use it. Its fingerprint is kept from its last pass
# beside the libraries' (`passed.json`), with the compilers' and QEMU's
# versions in it.
#
# `make test ALL=1` (or `LIBS=1`, its older name) runs every suite whatever
# changed, naming one in `ONLY=` runs it, and `make prepush` runs them all.
#
# `.claude/` holds the skills the sessions that build Kosmos follow - the
# humanizer, 29 November 2026 - which no image carries and no suite runs.
#
WRITING = ["docs", "book", "website", "README.md", "CLAUDE.md", ".claude"]


def image_docs():
    """The pages under docs/ the image carries, as the Makefile names them."""
    with open(os.path.join(ROOT, "Makefile")) as f:
        for line in f:
            if line.startswith("IMAGE_DOCS"):
                return line.split("=", 1)[1].split()
    raise SystemExit("FAIL: the Makefile names no IMAGE_DOCS - tools/gate.py reads it")


def only_tested(path):
    """Whether `path` is something no system image carries: a script on the
    Mac, an installed application's folder, a model the suites draw, or a
    test kit (`user/kits/<name>test`, `vkcts`)."""
    return (path.startswith(("tools/", "user/installed/", "assets/models"))
            or re.match(r"user/kits/(\w*test|vkcts)(/|$)", path) is not None)


def owned(suites):
    """What only the libraries' suites stand on: each one's watch, less what
    is shared, less any script a system suite runs itself - and only what no
    system image carries. A watch naming `user/lib` or the window manager
    used to take them out of the whole tree's fingerprint, so a change to
    `ui.lua` ran only the few suites that named it (`testing.md` 18.990)."""
    shared = set(RUNTIME + WEBKIT + W5)
    run = {a for s in suites if not s.watch for a in s.cmd if a.startswith("tools/")}
    return sorted({p for s in suites if s.watch for p in s.watch
                   if p not in shared and p not in run and only_tested(p)})


def system_print(suites):
    """What a suite without a watch stands on, as one hash."""
    import hashlib

    tree = fingerprint(["."] + [":(exclude)" + p for p in WRITING + owned(suites)])
    docs = fingerprint(image_docs(), toolchain=[])
    return hashlib.sha256((tree + docs).encode()).hexdigest()


#
# **A suite runs for what it exercises, and the files are worked out rather
# than written** (Diego, 23 November 2026: "a suite of os-core tests that
# test the servers drivers kits kernel and else", "And one for apps and
# other higher level parts"; `roadmap.md`, *Core and apps*, T1-T4). Of 236
# suites 184 named no `watch` and stood on the whole tree, so a change to
# one server ran 119 x86 suites. Each of them now names its **subjects** in
# `suite_subjects.py` - an app, a server, a kit, a driver - and
# `suitedeps.py` turns those into files: the build's `.d` files for C, the
# `use()` chains for Lua. Then:
#
#   * what no suite claims - the kernel, `arch/`, `hal/`, init, the
#     runtime - and the pieces every window stands on (`SHARED`) reach
#     every suite, as the whole tree did;
#   * a file some suites claim reaches those suites only;
#   * an application's file no suite claims (`APP_LEVEL`) reaches the
#     smoke tier alone, and the gate says nothing tests it;
#   * the smoke tier (`SMOKE`) stands on the whole tree, so any change runs
#     it: the desktop drawn, a window composed, a disk, the network.
#
# A suite whose subjects say `core` - it tests the system as a whole -
# stands on every server and driver as well.
#
SHARED = tuple(RUNTIME) + ("kernel/", "arch/", "hal/", "boot/", "lua/", "Makefile",
                           "user/lib/ui.lua", "user/lib/keys.lua", "user/lib/theme.lua",
                           "user/lib/wmproto.lua", "user/lib/files.lua",
                           "user/lib/filetypes.lua", "user/lib/wm/", "user/kits/gfx/",
                           "user/servers/console")
APP_LEVEL = ("user/bin/", "user/lib/", "user/installed/", "user/desktops/",
             "user/themes/", "user/pages/", "user/templates/", "user/tutorial/",
             "user/examples/", "tools/")


def image_makefile(text):
    """The Makefile less the commands of `host-check`, which only the host
    suite runs: what an image is made by."""
    kept, inside = [], False

    for line in text.splitlines():
        if line.startswith("host-check:"):
            inside = True
        elif inside and line and not line.startswith("\t"):
            inside = False
        elif inside:
            continue

        kept.append(line)

    return "\n".join(kept)


@functools.lru_cache(maxsize=None)
def makefile_now():
    with open(os.path.join(ROOT, "Makefile")) as f:
        return image_makefile(f.read())


@functools.lru_cache(maxsize=None)
def build_tools():
    """The scripts under tools/ the Makefile runs to make an image: shared,
    since each changes what every image holds. Any other script reaches
    only the suites that run it."""
    named = set(re.findall(r"tools/[\w./-]+\.(?:py|lua|sh|c)", makefile_now()))

    # A runner, a host test or the gate itself is not a builder.
    return tuple(sorted(p for p in named if not re.match(r"tools/(run_|test_|gate\.py|suite)", p)))
SMOKE = ("x86-display-5", "x86-headless", "x86-disk", "x86-network", "x86-scene")


def _files_under(paths):
    """Every file a list of files, folders and globs names, relative."""
    import glob as _glob

    out = set()

    for p in paths:
        full = os.path.join(ROOT, p)

        if any(c in p for c in "*?["):
            out.update(os.path.relpath(q, ROOT) for q in _glob.glob(full, recursive=True)
                       if os.path.isfile(q))
        elif os.path.isdir(full):
            for d, _, fs in os.walk(full):
                out.update(os.path.relpath(os.path.join(d, f), ROOT) for f in fs)
        elif os.path.isfile(full):
            out.add(p)

    return out


def subject_files(suites):
    """Each subject suite's own files, less what is shared: {name: set}."""
    import suite_subjects
    import suitedeps

    by_name = {s.name: s for s in suites}
    mine = {}

    for name, entry in suite_subjects.SUBJECTS.items():
        if name not in by_name or name in SMOKE:
            continue

        subjects = [x for x in entry["subjects"] if x != "core"]
        files = set(suitedeps.suite_files(subjects))
        files |= {a for a in by_name[name].cmd if a.startswith("tools/")}

        if "core" in entry["subjects"]:
            files |= {"user/servers", "user/drivers"}

        mine[name] = {p for p in _files_under(files)
                      if not p.startswith(SHARED + build_tools())}

    return mine


def tree_index(exclude):
    """Every file in the tree as {path: blob id}, less `exclude`."""
    return {p: h for p, h in blobs().items() if not p.startswith(exclude)}


def subject_prints(suites, system):
    """Each subject suite's fingerprint, and the application files nothing
    tests: ({name: print}, [path])."""
    import hashlib

    mine = subject_files(suites)
    claimed = set().union(*mine.values()) if mine else set()
    docs = set(image_docs())
    exclude = tuple(p for p in WRITING) + tuple(owned(suites))
    index = {p: h for p, h in tree_index(exclude).items()}
    index.update({p: h for p, h in tree_index(()).items() if p in docs})
    index["Makefile"] = hashlib.sha256(makefile_now().encode()).hexdigest()
    # And `VERSION`, which every commit with a bump changes: a suite that
    # stood on it would run on every commit for a number no suite reads.
    untested = sorted(p for p in index if p not in claimed
                      and (p.startswith(APP_LEVEL) or p == "VERSION")
                      and not p.startswith(SHARED + build_tools()))
    loose = set(untested)
    base = hashlib.sha256()

    for p in sorted(index):
        if p not in claimed and p not in loose:
            base.update(("%s %s\n" % (p, index[p])).encode())

    for cmd in TOOLCHAIN:
        base.update(_version(tuple(cmd)))

    prints = {}
    commands = {s.name: s.cmd for s in suites}

    for name, files in mine.items():
        h = base.copy()
        h.update(repr(commands[name]).encode())

        for p in sorted(files):
            h.update(("%s %s\n" % (p, index.get(p, "absent"))).encode())

        prints[name] = h.hexdigest()

    return prints, untested


@functools.lru_cache(maxsize=None)
def changed_since(since):
    """The files changed since commit `since`, and in the tree now."""
    git = ["git", "-C", ROOT]
    names = set()

    if since:
        r = subprocess.run(git + ["diff", "--name-only", since, "--"], capture_output=True)
        names |= set(r.stdout.decode().split())

    r = subprocess.run(git + ["status", "--porcelain", "--untracked-files=all"],
                       capture_output=True)
    names |= {l[3:] for l in r.stdout.decode().splitlines() if len(l) > 3}
    return names


@functools.lru_cache(maxsize=None)
def same_build_since(since):
    """Whether commit `since` made its images by the Makefile's same lines."""
    r = subprocess.run(["git", "-C", ROOT, "show", "%s:Makefile" % since], capture_output=True)
    return r.returncode == 0 and image_makefile(r.stdout.decode()) == makefile_now()


SSL = library("tools/run_ssl.py", "user/kits/ssltest", *W5)


def blobs(paths=None, root=ROOT):
    """Every file under `paths` (all of the tree for None) as {path: git's
    blob id of what it holds now}. **The same id committed or not**: a file
    being edited is hashed as git would name its blob, so committing it
    changes nothing here. `fingerprint` used to hash the status lines and
    the bytes beside the index's ids, and every commit after a gate made
    each watched suite look changed with not a byte different."""
    import hashlib

    git = ["git", "-C", root]
    spec = ["--"] + list(paths) if paths is not None else []
    index = {}

    for entry in subprocess.run(git + ["ls-files", "-s", "-z"] + spec, capture_output=True,
                                check=True).stdout.split(b"\0"):
        if entry:
            meta, name = entry.split(b"\t", 1)
            index[name.decode()] = meta.split()[1].decode()

    for entry in subprocess.run(git + ["status", "--porcelain", "-z",
                                       "--untracked-files=all"] + spec,
                                capture_output=True, check=True).stdout.split(b"\0"):
        if len(entry) <= 3 or entry[:1] == b"R":
            continue

        name = entry[3:].decode()

        try:
            with open(os.path.join(root, name), "rb") as f:
                data = f.read()
            index[name] = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
        except OSError:
            index.pop(name, None)       # deleted: as if never there

    return index


def fingerprint(paths, root=ROOT, toolchain=TOOLCHAIN):
    """What `paths` hold, as one hash: each file's blob id as it is now."""
    import hashlib

    h = hashlib.sha256()

    for name, blob in sorted(blobs(paths, root).items()):
        h.update(("%s %s\n" % (name, blob)).encode())

    for cmd in toolchain:
        h.update(_version(tuple(cmd)))

    return h.hexdigest()


_versions = {}


def _version(cmd):
    """What a compiler says it is, asked once a run."""
    if cmd not in _versions:
        try:
            _versions[cmd] = subprocess.run(list(cmd), capture_output=True).stdout
        except OSError:
            _versions[cmd] = b"none: " + cmd[0].encode()

    return _versions[cmd]


SUITES = [
    # Everything that boots nothing: the filesystem's format, the decoders,
    # the licences and every syscall's arguments, in seconds.
    Suite("host", ["make", "--no-print-directory", "host-check"]),
    #
    # **The LLM Kit on the Mac, five models held to llama.cpp: ten minutes of
    # a core, and it boots nothing**, so it names what it stands on rather than
    # the whole tree (testing.md 18.1003: every change ran it, a change to the
    # audio server among them). What `test_llm` is built from, its references,
    # and what the GPU's kernels header is made from - `make`'s own
    # prerequisites for it. The Makefile, as for every library suite, is not in
    # it, so a change to how it is built is `ONLY=host-llm` or `make prepush`.
    #
    # One model a suite (18.1007): the five in one were the whole gate's end.
    *[Suite("host-llm-%d" % (n + 1),
            ["make", "--no-print-directory", "host-llm-model", "LLM_MODEL=" + model],
            watch=LLM_HOST_WATCH)
      for n, model in enumerate(("phi-2.Q8_0", "phi-2.Q4_0", "qwen2.5-0.5b-instruct-q4_0",
                                 "qwen2.5-1.5b-instruct-q4_0", "qwen2.5-3b-instruct-q4_0"))],
    # **Broken files and packets** (`docs/security.md` X3): every C reader
    # given changed inputs under the undefined behaviour checks, two seconds
    # each and four at a time, and every input that was ever a fault. The seed
    # is the revision, so each version tries inputs no other has.
    Suite("host-broken", ["sh", "-c", "BROKEN_AT_ONCE=4 make --no-print-directory broken BROKEN_SECONDS=2 "
                     "BROKEN_SEED=$(sed 's/.*[.]//' VERSION)"],
          watch=["tools/broken", "tools/test_broken.c", "user/kits", "user/servers", "user/drivers",
                 "user/include", "user/init/elfimage.c", "hal/pc/smbios_decode.c",
                 "runtime/upstream/stb", "runtime/upstream/miniz", "runtime/upstream/bearssl"]),
    # The LLM Kit's steps on Vulkan, each held on this Mac's lavapipe
    # (`docs/xavier.md` X12, V3), named as `host-llm` is.
    # **What each suite stands on, held** (T1): the derivation's own checks,
    # with its control, and every suite's subjects naming real paths.
    Suite("host-gate", ["sh", "-c", "python3 tools/test_suitedeps.py && "
                                    "python3 tools/suite_subjects.py && "
                                    "python3 tools/test_gatelibs.py"],
          watch=["tools/gate.py", "tools/suitedeps.py", "tools/test_suitedeps.py",
                 "tools/suite_subjects.py", "tools/test_gatelibs.py", "Makefile"]),
    Suite("host-llmvk", ["make", "--no-print-directory", "host-llmvk-check"],
          watch=["user/kits/llm", "user/kits/vulkan/kvk.c", "user/kits/vulkan/kvk.h",
                 "user/include/utf8.h", "user/include/gpuproto.h",
                 "tools/test_llmvk.c", "tools/vkshaders.py", "tools/upstream.py"]),

    # What a message, a switch and an allocation cost, in instructions
    # counted by QEMU: a benchmark more than 2% over its baseline fails.
    Suite("bench", ["python3", "tools/run_bench.py", BENCH, "--timeout", "600"],
          watch=library("kernel", "arch/aarch64", "lua", "bench", "tools/run_bench.py")),

    # The kernel from inside: the largest test asset here, and the only thing
    # that exercises the kernel from inside it.
    Suite("arm-kernel", ["python3", "tools/run_tests.py", ARM_TEST, "--timeout", "90"]),

    # The same suite on a machine started at EL2, with the processor's
    # virtualization on: Nebula leaves its stub there, and a guest runs ten
    # instructions and stops (`docs/virtualization.md` V1).
    # 18 s alone, and past 30 beside the others.
    Suite("arm-sandbox", ["python3", "tools/run_tests.py", ARM_TEST, "--virt", "--timeout", "90"]),

    # And Alpine Linux in one: the ordinary image at EL2, `sandbox run alpine`
    # with Alpine's kernel and userland on a disk (`docs/virtualization.md` V3).
    Suite("arm-sandbox-linux", ["python3", "tools/run_sandbox.py", ARM]),
    # **Binder in the guest's kernel** (`docs/android.md` A1): with `lts`,
    # binderfs mounted and its three devices made; with `virt`, the control,
    # none. Android's two long suites, A2 and A3, are run by hand.
    Suite("arm-sandbox-androidbinder", ["python3", "tools/run_android_binder.py", ARM]),

    # And the Sandboxes window, by the pointer and the keyboard (S2).
    Suite("arm-sandboxwin", ["python3", "tools/run_sandboxwin.py", ARM]),
    # Linux in a Kosmos window: its screen through virtio-gpu (`docs/linux.md`
    # L2). Named `arm-sandbox-` so it runs with the sandboxes' in every gate.
    Suite("arm-sandbox-linuxwin", ["python3", "tools/run_linuxwin.py", ARM]),
    # And from its own disk (L4): made, set up from this Mac's copy of Alpine,
    # booted into `cage` - about four minutes, most of it the install.
    Suite("arm-sandbox-linuxsetup", ["python3", "tools/run_linuxsetup.py", ARM]),

    # And the same machine with nothing plugged into it. A second boot, but
    # of the ordinary image rather than the test one: what it checks is init
    # and the shell, which the test image replaces.
    Suite("arm-headless", ["python3", "tools/run_headless.py", ARM]),

    # Files on and off the image from this computer, which is what a
    # filesystem that is not FAT32 has to answer for.
    Suite("arm-interchange", ["python3", "tools/run_interchange.py", ARM]),

    # Kosmos Write inside the machine (`docs/write.md`): the faces as the
    # fonts name themselves, their measures, and a paragraph broken where
    # this Mac breaks it, each held to a reader of the fonts of its own.
    Suite("arm-write", ["python3", "tools/run_write.py", ARM]),
    Suite("x86-write", ["python3", "tools/run_write.py", X86], x86=True),

    # Attributes and the queries over them. M7's definition of done was a
    # live query and nothing here ever checked one: `qbench` measures how
    # fast a query is and would not notice it returning the wrong paths,
    # which is what it did on the disk for as long as the disk could answer.
    Suite("arm-queries", ["python3", "tools/run_queries.py", ARM]),
    Suite("x86-queries", ["python3", "tools/run_queries.py", X86], x86=True),

    # And the prompt as a place to work rather than a place to look. The
    # verbs check each other rather than a constant written in the harness:
    # `wc` says five lines, so `head` and `tail` have to name the first and
    # last two of exactly those.
    Suite("arm-shell", ["python3", "tools/run_shell.py", ARM]),
    Suite("x86-shell", ["python3", "tools/run_shell.py", X86], x86=True),

    # And Disk Benchmark, the instrument storage is being made fast with:
    # held to saying what it measured and what it could not, rather than to a
    # speed, since under QEMU the speed is QEMU's.
    Suite("arm-diskbench", ["python3", "tools/run_diskbench.py", ARM]),
    Suite("x86-diskbench", ["python3", "tools/run_diskbench.py", X86], x86=True),
    # The desktop answering while an installed application's image is read
    # off the disk (Diego, 29 September: Doom "will get the desktop stuck for
    # a second and then run").
    Suite("arm-launch", ["python3", "tools/run_launch.py", ARM]),
    Suite("x86-launch", ["python3", "tools/run_launch.py", X86], x86=True),

    # **Doom and Quake started with nothing to play** (`testing.md` 18.281):
    # an empty pak and an empty WAD take each engine through its start, its
    # first error and `exit`, back to Lua with nothing dead. Nothing in the
    # gate had started either engine - their games are id's and never in the
    # tree, so `make quake-check` needs a pak and runs outside it - and Quake
    # shipped to the M700 dying of a stale object on start.
    Suite("arm-nogame", ["python3", "tools/run_nogame.py", ARM]),
    Suite("x86-nogame", ["python3", "tools/run_nogame.py", X86], x86=True),

    # And what let that stale object through: a header changing rebuilds
    # everything that read it - every object whose own `.d` names
    # `kernel/syscall.h`, and the x86-64 kernel for a header of its own -
    # asked of make without building anything.
    Suite("rebuilds", ["python3", "tools/test_rebuilds.py"]),

    # **The lanes are instructions, not calls** (`roadmap.md` 6zz h): the
    # vector loops' loads and stores, in the objects these images were built
    # from, call no `memcpy` - which under `-ffreestanding` every one of
    # them did, on both machines, and no test on the Mac could see.
    Suite("lanes", ["python3", "tools/check_lanes.py"]),

    # **The disk server's wire** (`docs/diskfs.md` step 3): `/Home` speaks
    # `diskproto.h`, and fifteen requests it cannot say - the wrong size, no
    # such operation, a path with no end, lengths past their fields, tables
    # that are not flat, regions missing or too small, a format without its
    # words - are each refused with their own number, and the disk is as it
    # was afterwards.
    Suite("arm-diskwire", ["python3", "tools/run_diskwire.py", ARM]),
    Suite("x86-diskwire", ["python3", "tools/run_diskwire.py", X86], x86=True),

    # A program held to the folders it declares (`docs/confine.md` C4) tries
    # every way out of them, and one that declares none reaches them all.
    Suite("x86-confine", ["python3", "tools/run_confine.py", X86], x86=True),

    # The keyring (`docs/keyring.md`, K4): three boots - a disk given its
    # /Keyring, the same disk opened again, a keyring that does not open kept
    # aside - and its doors.
    Suite("arm-keyring", ["python3", "tools/run_keyring.py", ARM]),
    # And on x86 (11 October 2026): the keyring set aside the M700's whole
    # file over a kind its reader had not been told of, and the x86 gate had
    # no keyring suite to notice; taking a set-aside one back is its fourth.
    Suite("x86-keyring", ["python3", "tools/run_keyring.py", X86], x86=True),

    # The LLM server (`docs/xavier.md` X3): the tiny phi-2 in all three
    # forms, every answer from /Running/llm the kit's own byte for byte, the
    # refusals, a stop, and every answer's region given back.
    Suite("x86-llm", ["python3", "tools/run_llm.py", X86], x86=True),
    # And on Vulkan (`docs/xavier.md` X12, V4): `llm-vk.elf` in
    # /Home/System/LLM, started by init, every model on lavapipe, F16's
    # answers the kit's own byte for byte; the control boots with llm=cpu.
    # No `watch`: the server and the LLM Kit are the system image's too, and
    # a watched path leaves the whole tree's fingerprint (`owned`).
    Suite("x86-llm-vk", ["python3", "tools/run_llmvk.py", X86,
                         "build/user-x86_64-test/apps"], x86=True),
    # Xavier's window (`docs/xavier.md` X4): a conversation asked as a person
    # would, its answers the kit's own across it, a follow-up kept.
    Suite("x86-xavier", ["python3", "tools/run_assistant.py", X86], x86=True),
    Suite("x86-llmmon", ["python3", "tools/run_llmmon.py", X86], x86=True),
    Suite("x86-models", ["python3", "tools/run_models.py", X86], x86=True),
    Suite("x86-modelspage", ["python3", "tools/run_modelspage.py", X86], x86=True),

    # Passwords (K6): a keyring made on the Mac, the window used as a person
    # would - sorted, a row, Show, a note, search, Delete asked and done.
    Suite("arm-passwords", ["python3", "tools/run_passwords.py", ARM]),
    Suite("x86-passwords", ["python3", "tools/run_passwords.py", X86], x86=True),

    # **A disk that answers slowly is waited for** (`testing.md` 18.339): the
    # disk throttled to 16 KB a second through QMP, and a 160 KB file nothing
    # had read is read whole. The kernel's virtio drivers gave a request up
    # after a count - about a second under TCG, 0.4 s on the PC - and then
    # ran one behind the device for good: on 1 October every file in /Home
    # read as 0 bytes for the rest of a session, while this gate filled the
    # Mac. Both machines, since the PC's bound was the shorter.
    Suite("arm-slowdisk", ["python3", "tools/run_slowdisk.py", ARM]),
    Suite("x86-slowdisk", ["python3", "tools/run_slowdisk.py", X86], x86=True),

    # **Faces off the disk** (`testing.md` 18.341): Japanese, Korean and
    # Chinese from `/Home/Fonts`, loaded the first time a character needs
    # one, a face not on the disk asked for once, the glyph table past its
    # old 128, and bytes that are not a face refused. Both machines, since
    # the kit is compiled for each.
    Suite("arm-fonts", ["python3", "tools/run_fonts.py", ARM]),
    Suite("x86-fonts", ["python3", "tools/run_fonts.py", X86], x86=True),

    # **The profiler** (`roadmap.md`, the App Inspector's first step): a
    # loop that is only the interpreter has to come out Lua and a copy that
    # is only C has to come out C, named from the symbols that ran; about a
    # sample a processor a tick, none lost; no right, no profile; one at a
    # time. Both boards, because the tick is taken in each one's own trap.
    Suite("arm-profile", ["python3", "tools/run_profile.py", ARM]),
    Suite("x86-profile", ["python3", "tools/run_profile.py", X86], x86=True),

    # **The Mac runs commands on a Kosmos machine, by Telnet** (`roadmap.md`,
    # remote): `telnetd` started as a development stick starts it, and the
    # Mac's own `kosmos_telnet.py` through a forwarded port - output, a line
    # read, an exit code, Control-C, and a file with every byte value, whole.
    Suite("arm-telnetd", ["python3", "tools/run_telnetd.py", ARM]),
    Suite("x86-telnetd", ["python3", "tools/run_telnetd.py", X86], x86=True),

    # **The Mac signs in over SSH** (`docs/ssh.md`, S4): `sshd` started by
    # the boot line and the Mac's own `/usr/bin/ssh` - a key, the password,
    # a command and its exit status, a terminal and Control-C, the wait
    # after three wrong, a key removed.
    Suite("x86-sshd", ["python3", "tools/run_sshd.py", X86], x86=True),
    Suite("x86-vt", ["python3", "tools/run_vt.py", X86], x86=True),
    Suite("x86-ssh", ["python3", "tools/run_sshc.py", X86], x86=True),
    Suite("x86-remoteterm", ["python3", "tools/run_remoteterm.py", X86], x86=True),
    # Remote Screen, the VNC client (`docs/screens.md`): a server written in
    # the suite serves a picture with every ZRLE subencoding, VNC Auth held
    # to OpenSSL's DES; the picture exact by ZRLE, after a change, a smaller
    # screen and by Raw; a click and keys as read there; this machine's vncd.
    Suite("x86-screens", ["python3", "tools/run_screens.py", X86], x86=True),
    # Network's Ethernet page (`docs/netsettings.html`): the link's speed,
    # the cable off and on, DHCP or typed in, kept across a stack restart.
    Suite("x86-netsettings", ["python3", "tools/run_netsettings.py", X86]),
    Suite("x86-handover", ["python3", "tools/run_handover.py", X86]),
    Suite("x86-handed", ["python3", "tools/run_handed.py", X86]),
    Suite("x86-panel", ["python3", "tools/run_panel.py", X86]),
    Suite("x86-groove", ["python3", "tools/run_groove.py", X86]),
    Suite("x86-language", ["python3", "tools/run_language.py", X86]),
    Suite("x86-connections", ["python3", "tools/run_connections.py", X86]),

    # **Randomness, from every source a machine can have and none** (HTTPS
    # step 1): virtio-rng on both boards, RDRAND on x86's `max` processor,
    # and a machine with neither refusing rather than pretending.
    Suite("entropy", ["python3", "tools/run_entropy.py", ARM, X86], x86=True),

    # **Servers started again when they die** (`docs/restart.md`, step 2):
    # the program store and the library store killed and started again by
    # init on the same endpoints, a program and a library through each, and
    # the fourth death in a minute given up on.
    Suite("x86-restart", ["python3", "tools/run_restart.py", X86], x86=True),

    # **HTTPS, through the TLS Kit** (BearSSL): `fetch https://` from a TLS
    # server on this Mac - a page whole, and refused for another name, an
    # expired certificate, an authority it was not given, and no --cacert.
    Suite("arm-tls", ["python3", "tools/run_tls.py", ARM]),
    Suite("x86-tls", ["python3", "tools/run_tls.py", X86], x86=True),

    # **Mail's conversations** (`docs/mail.md` M2): `imap.lua` and
    # `smtp.lua` against `mailpeer.py` on this Mac, over TLS - signed in and
    # refused, mailboxes, a message fetched into a file and read by the Mail
    # Kit, 420 KB whole, a flag, a move and an append on the server, CONDSTORE,
    # IDLE, and a message sent with STARTTLS. Its second part is `maild`
    # (M3): an account kept as files, IDLE's arrival said, the server's
    # changes caught up. Its third is the window (M4): an account added
    # through Add Account, messages read, flagged, deleted and archived.
    Suite("arm-mail", ["python3", "tools/run_mail.py", ARM]),
    Suite("x86-irc", ["python3", "tools/run_chat.py", X86], x86=True),
    Suite("x86-irc-window", ["python3", "tools/run_chat.py", X86, "--window"], x86=True),
    Suite("x86-irc-login", ["python3", "tools/run_chat.py", X86, "--login"], x86=True),
    # Kosmos's own chat server (`docs/irc.md`, S1 and S2), and Chat with it.
    Suite("x86-ircd", ["python3", "tools/run_ircd.py", X86], x86=True),
    Suite("x86-ircd-chat", ["python3", "tools/run_ircd.py", X86, "--chat"], x86=True),
    Suite("x86-ircd-window", ["python3", "tools/run_ircd.py", X86, "--window"], x86=True),
    # News's background half (`docs/news.md` N2): `newsd` against feeds
    # served from this Mac by `newspeer.py` - eight at a time, a 301, the
    # second look all 304, a new item, a failure moving the next look out.
    Suite("x86-news", ["python3", "tools/run_news.py", X86], x86=True),
    Suite("x86-transfer", ["python3", "tools/run_transfer.py", X86], x86=True),
    Suite("x86-transfer-window", ["python3", "tools/run_transfer.py", X86, "--window"], x86=True),
    Suite("x86-mail", ["python3", "tools/run_mail.py", X86], x86=True),
    Suite("arm-mail-2", ["python3", "tools/run_mail.py", ARM, "--part", "2"]),
    Suite("x86-mail-2", ["python3", "tools/run_mail.py", X86, "--part", "2"],
          x86=True),
    Suite("arm-mail-3", ["python3", "tools/run_mail.py", ARM, "--part", "3"]),
    Suite("x86-mail-3", ["python3", "tools/run_mail.py", X86, "--part", "3"],
          x86=True),
    # Its fourth is the composer (M6): Reply All, a new message completed
    # and with a Bcc, a draft kept on the server and sent, a refusal.
    Suite("arm-mail-4", ["python3", "tools/run_mail.py", ARM, "--part", "4"]),
    Suite("x86-mail-4", ["python3", "tools/run_mail.py", X86, "--part", "4"],
          x86=True),
    # Its fifth is attachments (M7): saved, opened, attached and sent,
    # carried by Forward.
    Suite("arm-mail-5", ["python3", "tools/run_mail.py", ARM, "--part", "5"]),
    Suite("x86-mail-5", ["python3", "tools/run_mail.py", X86, "--part", "5"],
          x86=True),
    # Its sixth is several accounts (M8): All Inboxes, Flagged, a search
    # in all mail, a reply and a From over two servers.
    Suite("arm-mail-6", ["python3", "tools/run_mail.py", ARM, "--part", "6"]),
    Suite("x86-mail-6", ["python3", "tools/run_mail.py", X86, "--part", "6"],
          x86=True),
    # Its seventh is POP3: `pop3.lua` against the peer's maildrop, and
    # `maild` keeping a POP3 account.
    Suite("arm-mail-7", ["python3", "tools/run_mail.py", ARM, "--part", "7"]),
    Suite("x86-mail-7", ["python3", "tools/run_mail.py", X86, "--part", "7"],
          x86=True),
    Suite("x86-mail-8", ["python3", "tools/run_mail.py", X86, "--part", "8"], x86=True),
    Suite("x86-mail-9", ["python3", "tools/run_mail.py", X86, "--part", "9"], x86=True),
    Suite("x86-mail-10", ["python3", "tools/run_mail.py", X86, "--part", "10"], x86=True),
    # R0 against the server (`docs/mailrework.md`): 10,000 messages served,
    # the window over them, and a composer's addresses from the worker.
    Suite("x86-mail-11", ["python3", "tools/run_mail.py", X86, "--part", "11"], x86=True),
    # Its twelfth is a message drawn by WebKit (`docs/mailweb.md` W3-W6), the
    # WebKit image on the disk as JetSki's suites put it: flex and grid and
    # a `cid:` picture by their pixels, nothing fetched before Load
    # Pictures, no script run, a link handed to JetSki.
    Suite("x86-mail-13", ["python3", "tools/run_mail.py", X86, "--part", "13"], x86=True),
    Suite("x86-mail-14", ["python3", "tools/run_mail.py", X86, "--part", "14"], x86=True),
    Suite("x86-mail-15", ["python3", "tools/run_mail.py", X86, "--part", "15"], x86=True),
    Suite("x86-mail-16", ["python3", "tools/run_mail.py", X86, "--part", "16"], x86=True),
    Suite("x86-mail-17", ["python3", "tools/run_mail.py", X86, "--part", "17"], x86=True),
    Suite("x86-mail-18", ["python3", "tools/run_mail.py", X86, "--part", "18"], x86=True),
    Suite("x86-mail-12", ["python3", "tools/run_mail.py", X86, "--part", "12"], x86=True),
    Suite("x86-mail-19", ["python3", "tools/run_mail.py", X86, "--part", "19"], x86=True),

    # **smbfs connects, signed and sealed** (`docs/sharing.md` N2 and N4),
    # in one machine on ten Samba peers run as the user on this Mac: 3.1.1
    # signed and sealed, a wrong password and nobody refused in words, SMB 1
    # alone refused, a peer stopped mid-negotiation never stopping `share
    # status` answering - its bound passing while the rest runs; then every
    # dialect from 2.0.2 to 3.1.1, each record held to what a relay saw on
    # the wire, and the control that bites - one byte changed of a signed
    # answer (HMAC and CMAC) and of a sealed one, refused in words with
    # nothing handed over. Two suites were three until 6 October (N2's and
    # N4's machines and peers started once, `testing.md` 18.410).
    Suite("arm-share", ["python3", "tools/run_share.py", ARM]),
    Suite("x86-share", ["python3", "tools/run_share.py", X86], x86=True),

    # **A share is a folder, gone away and back** (`docs/sharing.md` N3 and
    # N5), on a peer of its own: `ls /Network`, the 2,000 names, a file
    # whole and in a hundred pieces against this Mac's bytes, `cat`, `cp`,
    # dates, writes refused in words, Tracker opening it; the peer stopped -
    # memory marked as last heard, "not answering", a read in flight ended
    # in words; continued, signed into again by itself; restarted, tried at
    # 2, 4 and 8 seconds and signed into by `share retry`; let go of while
    # away, and never tried again.
    Suite("arm-share-2", ["python3", "tools/run_share.py", ARM, "--part", "2"]),

    # **The keyring remembers a share** (`docs/keyring.md`, K5): remembered
    # once the peer takes the password, shown, signed in again with nothing
    # typed, connected at start on the next boot of the same disk, and a
    # changed password refused in words with the entry kept. Three boots.
    Suite("arm-share-4", ["python3", "tools/run_share.py", ARM, "--part", "4"]),
    Suite("x86-share-4", ["python3", "tools/run_share.py", X86, "--part", "4"], x86=True),
    Suite("x86-share-2", ["python3", "tools/run_share.py", X86, "--part", "2"],
          x86=True),

    # **The windows of sharing** (`docs/sharing.md` N6), on the desktop and
    # a peer of their own: Connect to Server by the keyboard, its password's
    # field drawing none of it - said and on the screen; Tracker at the
    # share, its Network group, status line and Modified column; a second
    # share chosen from the server's list on the same session; Tracker's
    # clock apart from its paints, counted by smbfs; the amber band of a
    # server gone away and Try now; a remembered server's page; and File
    # sharing's switch disabled. One board: it is Lua over the kit and the
    # window manager, and smbfs's C is held on both by the suites above.
    Suite("arm-share-3", ["python3", "tools/run_share.py", ARM, "--part", "3"]),
    Suite("x86-share-3", ["python3", "tools/run_share.py", X86, "--part", "3"], x86=True),

    # **The Servers window** (`roadmap.md`, remote step 6): opened over
    # Telnet on the M700's own boot, seeing the session that opened it, a
    # Disconnect ending that session, and the web server it kept to start
    # with the machine serving a page after the next boot.
    Suite("arm-servers", ["python3", "tools/run_servers.py", ARM]),
    Suite("x86-servers", ["python3", "tools/run_servers.py", X86], x86=True),
    Suite("x86-attacked-1", ["python3", "tools/run_attacked.py", X86, "1", "ssh", "vnc", "telnet"],
          x86=True),
    Suite("x86-attacked-2", ["python3", "tools/run_attacked.py", X86, "1", "smb", "chat", "http"],
          x86=True),
    Suite("x86-tcploss", ["python3", "tools/run_tcploss.py", X86], x86=True),
    Suite("x86-tcpin", ["python3", "tools/run_tcpin.py", X86], x86=True),
    Suite("x86-tcpfar", ["python3", "tools/run_tcpin.py", X86, "--far"], x86=True),
    Suite("x86-tcpmtu", ["python3", "tools/run_tcploss.py", X86, "--mtu"], x86=True),
    Suite("x86-udp", ["python3", "tools/run_udp.py", X86], x86=True),
    Suite("x86-firewall", ["python3", "tools/run_firewall.py", X86], x86=True),
    Suite("x86-firewalld", ["python3", "tools/run_firewalld.py", X86], x86=True),
    Suite("x86-firewallwin", ["python3", "tools/run_firewallwin.py", X86], x86=True),
    Suite("x86-timed", ["python3", "tools/run_timed.py", X86], x86=True),
    Suite("x86-tun", ["python3", "tools/run_tun.py", X86], x86=True),
    Suite("x86-vpn", ["python3", "tools/run_vpn.py", X86], x86=True),
    Suite("x86-vpnwin", ["python3", "tools/run_vpnwin.py", X86], x86=True),
    Suite("x86-lock-keyring", ["python3", "tools/run_lock_keyring.py", X86], x86=True),
    # The lock screen (`docs/login.md` L3): Super+L, no window in the scene,
    # keys kept from the window behind, three wrong tries and a wait.
    Suite("x86-lock", ["python3", "tools/run_lock.py", X86], x86=True),
    # Signing in at boot (`docs/login.md` D18): three boots of one disk.
    Suite("x86-autologin", ["python3", "tools/run_autologin.py", X86], x86=True),
    Suite("x86-lockpage", ["python3", "tools/run_lockpage.py", X86], x86=True),
    Suite("x86-mdns", ["python3", "tools/run_mdns.py", X86], x86=True),
    Suite("x86-switcher", ["python3", "tools/run_switcher.py", X86], x86=True),
    Suite("x86-shortcuts", ["python3", "tools/run_shortcuts.py", X86], x86=True),
    Suite("x86-welcome", ["python3", "tools/run_welcome.py", X86], x86=True),
    Suite("x86-quick", ["python3", "tools/run_quick.py", X86], x86=True),
    Suite("x86-launcher", ["python3", "tools/run_launcher.py", X86], x86=True),
    # Motion (`docs/astra.md` A5): the minimise outline into the bar's button.
    Suite("x86-motion", ["python3", "tools/run_motion.py", X86], x86=True),
    # A keyboard's play, next and stop sent to the window making sound, or
    # called Music (`docs/usb.md` 9d).
    Suite("x86-mediakeys", ["python3", "tools/run_mediakeys.py", X86], x86=True),
    # The desktop at boot (`docs/pewter.md` P1): the loading screen a bare
    # `wm` starts, told of each piece, and Astra in its own style.
    Suite("x86-desktops", ["python3", "tools/run_desktops.py", X86], x86=True),
    Suite("x86-glass", ["python3", "tools/run_glass.py", X86], x86=True),
    Suite("x86-menus", ["python3", "tools/run_menus.py", X86], x86=True),
    # **The three dots in twelve windows** (`docs/dots.html`): each one's
    # own row and Shortcuts read through `automate.lua`, and a row pressed.
    Suite("x86-dots", ["python3", "tools/run_dots.py", X86], x86=True),
    Suite("x86-clipboard-1", ["python3", "tools/run_clipboard.py", "1", X86], x86=True),
    Suite("x86-clipboard-2", ["python3", "tools/run_clipboard.py", "2", X86], x86=True),
    Suite("x86-clipboard-3", ["python3", "tools/run_clipboard.py", "3", X86], x86=True),
    Suite("x86-clipboard-4", ["python3", "tools/run_clipboard.py", "4", X86], x86=True),
    Suite("x86-select", ["python3", "tools/run_select.py", X86], x86=True),
    Suite("x86-fsprobe", ["python3", "tools/run_fsprobe.py", X86], x86=True),
    Suite("x86-deskdrive", ["python3", "tools/run_deskdrive.py", X86], x86=True),
    Suite("x86-tracker", ["python3", "tools/run_tracker.py", X86], x86=True),
    Suite("x86-ask", ["python3", "tools/run_ask.py", X86], x86=True),
    Suite("x86-trackerlist", ["python3", "tools/run_trackerlist.py", X86], x86=True),
    Suite("x86-wallpapers", ["python3", "tools/run_wallpapers.py", X86], x86=True),
    Suite("x86-prefsystem", ["python3", "tools/run_prefsystem.py", X86], x86=True),
    Suite("x86-magnet", ["python3", "tools/run_magnet.py", X86], x86=True),
    Suite("x86-ahci", ["python3", "tools/run_ahci.py", X86], x86=True),
    Suite("x86-satahome", ["python3", "tools/run_sata_home.py", X86], x86=True),
    # Every partition of a computer's own disk in the Drives window, Kosmos's
    # own named and in use, its Home never served twice (`docs/drives.md`).
    Suite("x86-satadrives", ["python3", "tools/run_sata_drives.py", X86], x86=True),
    Suite("x86-virtprobe", ["python3", "tools/run_virtprobe.py", X86], x86=True),
    # Quick Look (`docs/quicklook.html`, Q1): Space shows a file in a panel
    # over Tracker - a picture at its own size, anything else as its facts,
    # the arrows through the folder, Escape and Return.
    Suite("x86-quicklook", ["python3", "tools/run_quicklook.py", X86], x86=True),
    # Preview's window (`docs/preview.md`, V2), in media.elf so a film plays.
    Suite("x86-preview", ["python3", "tools/run_preview.py", X86, "build/user-x86_64-test/apps"],
          x86=True),
    # Words found and copied in it (V5).
    Suite("x86-previewwords", ["python3", "tools/run_previewwords.py", X86], x86=True),
    # The preview panel beside Tracker's list (`docs/trackerpreview.html`).
    Suite("x86-previewpane", ["python3", "tools/run_previewpane.py", X86], x86=True),
    # An answer read as it arrives, from this computer and from services
    # stood in for here (`docs/xavierclient.md`, L1 and L2).
    Suite("x86-askmodel", ["python3", "tools/run_askmodel.py", X86], x86=True),
    # Xavier's Services sheet: keys kept, refused and removed, and the limit.
    # A model at a service asked from the window, against a server here.
    Suite("x86-xavierasks", ["python3", "tools/run_xavierasks.py", X86], x86=True),
    Suite("x86-modelservices", ["python3", "tools/run_modelservices.py", X86], x86=True),
    Suite("x86-smbd", ["python3", "tools/run_smbd.py", X86], x86=True),

    # **The Deskbar as a dock, in Starlight** (Night until 1 December 2026) (`roadmap.md`, a dock at the
    # bottom): moved there as Preferences moves it, floating and centred
    # with its strip at the top, a maximised window ending above it, the
    # Kosmos menu upwards and its button dark once the menu is dismissed,
    # the whole width, and the top again. One board: it is Lua over the
    # window manager, the same on both. In two halves side by side since 20
    # November (`--part`): the dock floating - its icons, the Kosmos menu,
    # the launcher - with the wallpaper; and the bar moved - the whole
    # width, the top and the captures there, its size, four times by one
    # program, a missing pin. It was the gate's longest suite, at 359 s.
    Suite("x86-dock-1", ["python3", "tools/run_dock.py", X86, "--part", "1"], x86=True),
    Suite("x86-dock-2", ["python3", "tools/run_dock.py", X86, "--part", "2"], x86=True),
    # Preferences' Mouse page (6zi): the double click's speed told to every
    # window, and the pointer's kept and applied at the desktop's start,
    # on a PS/2 mouse as the M700's is relative.
    Suite("x86-mouse", ["python3", "tools/run_mouse.py", X86], x86=True),
    # Pointer capture (`docs/quake3e.md` Q1): on a PS/2 mouse, a window
    # given the pointer gets motion past the screen's edge, a press at its
    # middle, and gives it back on Super.
    Suite("x86-capture", ["python3", "tools/run_capture.py", X86], x86=True),
    # A window that draws itself (`docs/astra-display.md` D2): the same
    # window drawn here and sent, pixel for pixel, and what each costs.
    Suite("x86-drawself", ["python3", "tools/run_drawself.py", X86], x86=True),
    # The desktop composed in C (`docs/astra-display.md` D3a): every pass
    # composed by the scene and by the Lua it replaced, and compared.
    Suite("x86-scene", ["python3", "tools/run_scene.py", X86], x86=True),

    # **Maps** (`docs/maps.md`): the Map Kit inside the machine - Port Alder
    # carried in the image, opened, a tile decoded, drawn and labelled (M3) -
    # and the window as it grows. x86-64 only, for now (`CLAUDE.md`).
    Suite("x86-maps", ["python3", "tools/run_maps.py", X86], x86=True),
    Suite("x86-weather", ["python3", "tools/run_weather.py", X86], x86=True),
    # **Photo Viewer** (`docs/photos.md` V1-V3): a folder of pictures
    # opened, stepped through, zoomed and shown full screen, its EXIF in the Info panel.
    Suite("x86-photos", ["python3", "tools/run_photos.py", X86, "build/user-x86_64-test/apps"],
          x86=True),
    # **Its crop, straighten and Save Copy** (V6, V7), in media.elf. Its
    # controls are `--beside` and `--no-undo`.
    Suite("x86-photocrop", ["python3", "tools/run_photocrop.py", X86, "build/user-x86_64-test/apps"],
          x86=True),
    # **Its Adjust** (V5), in media.elf. Its controls are `--unlit` and
    # `--uneven`.
    Suite("x86-photoadjust", ["python3", "tools/run_photoadjust.py", X86, "build/user-x86_64-test/apps"],
          x86=True),
    # **Its Export sheet**, in media.elf. Its controls are `--whole` and
    # `--place`.
    Suite("x86-photoexport", ["python3", "tools/run_photoexport.py", X86, "build/user-x86_64-test/apps"],
          x86=True),
    Suite("x86-sketch", ["python3", "tools/run_sketch.py", X86], x86=True),
    # **Kosmos Paint** (`docs/photoedit.md` P3), in media.elf from its disk:
    # a picture and a Multiply layer composed as the host works it out,
    # saved as a .paint and opened again. Its control is `--normal`.
    Suite("x86-paint", ["python3", "tools/run_paint.py", X86,
                        "build/user-x86_64-test/apps"], x86=True),
    # **Copy where a picture is shown** (`docs/clipboard.md` C6): Camera,
    # Video and Cafesa3D's render. Its control is `--no-copy`.
    Suite("x86-copypicture", ["python3", "tools/run_copypicture.py", X86,
                              "build/user-x86_64-test/apps"], x86=True),
    # **Its brush and eraser** (P7b): a stroke painted in Ink, undone and
    # redone, and the eraser's. Its control is `--no-tool`.
    Suite("x86-paintbrush", ["python3", "tools/run_paintbrush.py", X86,
                             "build/user-x86_64-test/apps"], x86=True),
    # **Kosmos Backlog's way to the Mac** (`docs/backlog.md` B2): `report`
    # on the machine, `tools/backlog.py` pulling and answering over Telnet.
    # Its control is `--forgetful`.
    Suite("x86-backlog-pull", ["python3", "tools/run_backlog_pull.py", X86], x86=True),
    # **Kosmos Backlog's window** (`docs/backlog.md` B3): 300 items read on
    # the worker, the sidebar's counts, a search, a conversation, a
    # thumbnail, and an answer arriving by the folder's pulse. Its control
    # is `--elsewhere`.
    Suite("x86-backlog", ["python3", "tools/run_backlog.py", X86], x86=True),
    # **Screenshot, S1** (`docs/screenshot.md`): the arrow left out of a
    # picture and put in with --pointer, and each stage timed. Its control
    # is `--arrow-in`.
    Suite("x86-screenshot-app", ["python3", "tools/run_screenshot_app.py", X86], x86=True),
    # Screenshot S4: the capture bar, its keys, the timer and Record Screen.
    Suite("x86-capture-bar", ["python3", "tools/run_capture_bar.py", X86], x86=True),
    # Screenshot S5: the thumbnail after a capture, and the banner without it.
    Suite("x86-screenshot-after", ["python3", "tools/run_screenshot_after.py", X86], x86=True),
    # **The Picture Kit inside Kosmos** (`docs/photoedit.md` P2): the
    # pictures test_picture checks on this Mac, decoded in media.elf to the
    # same size, depth and pixels. Its control is `--ignore-orientation`.
    Suite("x86-picturekit", ["python3", "tools/run_picturekit.py", X86,
                          "build/user-x86_64-test/apps"], x86=True),

    # **The tiles server's sources** (`docs/flight.md` F1): elevation PNGs and
    # slow imagery JPEGs served from the Mac at once, the elevation all come
    # while the imagery is still coming, each kept and decoded by its format.
    Suite("x86-tiles", ["python3", "tools/run_tiles.py", X86], x86=True),

    # **Notifications on the desktop** (`roadmap.md`, *Notifications*, step
    # 2): a banner that keeps nobody's keys, gone by itself; an alert, its
    # cross; a press that opens; Do Not Disturb; the history from the clock.
    Suite("x86-notify", ["python3", "tools/run_notify.py", X86], x86=True),
    # What is placed by the screen's edge, at 125% and 200%.
    Suite("x86-scaled", ["python3", "tools/run_notify.py", X86, "--scaled"], x86=True),
    Suite("x86-controls", ["python3", "tools/run_controls.py", X86], x86=True),
    # Every application opened, listed and pressed by name, with nothing
    # written for it in any of them.
    Suite("x86-scriptable-1", ["python3", "tools/run_scriptable.py", X86, "1"], x86=True),
    Suite("x86-scriptable-2", ["python3", "tools/run_scriptable.py", X86, "2"], x86=True),
    Suite("x86-automate", ["python3", "tools/run_automate.py", X86], x86=True),
    Suite("x86-autod", ["python3", "tools/run_autod.py", X86], x86=True),
    # A person asked before a program uses another's window.
    Suite("x86-consent", ["python3", "tools/run_consent.py", X86], x86=True),
    # What a person allowed each program on the disk, kept for its files.
    Suite("x86-permits", ["python3", "tools/run_permits.py", X86], x86=True),
    Suite("x86-appaccess", ["python3", "tools/run_appaccess.py", X86], x86=True),
    Suite("x86-automations", ["python3", "tools/run_automationswin.py", X86], x86=True),
    Suite("x86-folders", ["python3", "tools/run_livefolders.py", X86], x86=True),
    # The PDF Kit for the reader (`docs/pdfview.md` step 1): a page's text,
    # the outline, a JPEG in a page - and none of them without.
    Suite("x86-pdfkit", ["python3", "tools/run_pdfkit.py", X86], x86=True),
    # The PDF Viewer's window (`docs/pdfview.md` step 2): the whole document
    # at Fit width, keys, zoom, menus by name, resized.
    Suite("x86-pdfview", ["python3", "tools/run_pdfview.py", X86], x86=True),
    # A driver that hangs, ended and started again (`docs/restart.md`, step 6).
    Suite("x86-watchdog", ["python3", "tools/run_watchdog.py", X86], x86=True),
    # And one that keeps failing said to a person, with Try Again.
    Suite("x86-setaside", ["python3", "tools/run_setaside.py", X86], x86=True),
    # Windows that draw their own pixels, at 125% (`docs/ui.md` 16.18).
    Suite("x86-sharp", ["python3", "tools/run_sharp.py", X86], x86=True),

    # The old browser's two suites, `arm-`/`x86-browser-1` and `-2`, went with
    # it on 17 November 2026 (`roadmap.md`, *The old browser removed*); JetSki
    # is held by `x86-jetski`. NetSurf, the engine Mail drew HTML with after
    # it, went on 6 December 2026, when Mail moved to WebKit
    # (`docs/mailweb.md` W6); `x86-mail-12` holds Mail's WebKit pane.

    # **The camera recorded** (`roadmap.md` 6d 8f), on a machine of its own
    # with a disk, since the display harness's have none and a recording is
    # written to kfs: R, four seconds, R, and the file read back by the video
    # player's own MP4 reader. Both boards, because the encoder is NEON on
    # one and SSE2 on the other.
    Suite("arm-record", ["python3", "tools/run_record.py", ARM, "build/user-test/apps"]),
    Suite("x86-record", ["python3", "tools/run_record.py", X86,
                         "build/user-x86_64-test/apps"], x86=True),
    # **The Screen Recorder filmed the screen** (`docs/screenrecord.md` R3):
    # Plasma and five seconds of it, a screenshot taken beside the
    # recording, and the film read back and decoded. x86-64 only, as the
    # whole gate is for now.
    Suite("x86-record-screen", ["python3", "tools/run_record_screen.py", X86,
                                "build/user-x86_64-test/apps"], x86=True),
    # **The tour** (`docs/website.md`): a tour of two scenes filmed by
    # `tour record`, its scenes' times beside the film - how the website's
    # film is made, again for every release.
    Suite("x86-tour", ["python3", "tools/run_tour.py", X86], x86=True),

    # **System Monitor on AArch64** - what `arm-sysapps` held of Processes
    # and Monitor until `docs/sysmonitor.md` S9 retired Process Viewer:
    # every row's privilege is an exception level there, a ring here.
    Suite("arm-sysmon", ["python3", "tools/run_sysmon.py", ARM]),
    # System Monitor (`docs/sysmonitor.md` S3-S6): the inventory's rows 1-86,
    # 96-99 and 102 on their pages, Memory and Heat and power among them,
    # QEMU's absences - TjMax, PL1 and PL2 too - the cost of a sample, pages
    # by a click, Monitor's paces held to the counter, and the Deskbar's
    # meters.
    Suite("x86-sysmon", ["python3", "tools/run_sysmon.py", X86], x86=True),
    # System Monitor's second half (S5): a FAT stick read by `reader` and the
    # network pulled by `pull`, the GPU, Disks and Network pages, the strip.
    Suite("x86-sysmon-io", ["python3", "tools/run_sysmon.py", X86, "--io"], x86=True),
    # And on twenty-four processors: every core read, no word cut.
    Suite("x86-sysmon-cores", ["python3", "tools/run_sysmon.py", X86, "--cores"], x86=True),
    # The Scheduler: its lanes, Fair on every core and back, a turn, and
    # game mode said to be next (`docs/scheduler.md` G1-G2).
    Suite("x86-scheduler", ["python3", "tools/run_scheduler.py", X86], x86=True),
    Suite("x86-install", ["python3", "tools/run_install.py", X86], x86=True),
    # The GPU's programs, `gpustat`, contexts on the stand-in and the
    # rendering modes, with no Intel GPU (`run_gpu.py`, `run_gpumon.py` until
    # GPU Monitor was retired in S9).
    Suite("x86-gpu", ["python3", "tools/run_gpu.py", X86], x86=True),
    # This Machine: every device a card, By connection and No driver
    # pressed (`docs/machine.md` M3).
    Suite("x86-machine", ["python3", "tools/run_machine.py", X86], x86=True),
    Suite("x86-fractal", ["python3", "tools/run_fractal.py", X86], x86=True),
    Suite("x86-packages", ["python3", "tools/run_packages.py", X86], x86=True),
    Suite("x86-essentials", ["python3", "tools/run_essentials.py", X86], x86=True),
    Suite("x86-packages-signed", ["python3", "tools/run_packagessigned.py", X86], x86=True),
    # Install on request: an offered application opened by name, brought
    # with its dependency first (`docs/packages.md` P6).
    Suite("x86-onrequest", ["python3", "tools/run_onrequest.py", X86], x86=True),
    # Updating at login, shown (`docs/updating.md`): one banner that fills,
    # dependencies first, a click on one still waiting opened when it is
    # in, the end said; Do Not Disturb's ring; the server gone mid-way, an
    # alert, and Try Again finishing it.
    Suite("x86-updating", ["python3", "tools/run_updating.py", X86], x86=True),

    # **The editor, typed at through a keyboard** (`roadmap.md` 6n, steps 0
    # and 1): QEMU's own keys - the virtio keyboard on one board, the PS/2
    # controller on the other - through the board's sequences with their
    # modifiers, the window manager and the kit, to `ui.editor` selecting,
    # undoing and saving. The file has to be exactly what the keys meant.
    Suite("arm-editor", ["python3", "tools/run_editor.py", ARM]),

    # Kosmos Write's window (`docs/write.md` W4): the page on the screen held
    # line by line to the PDF it exports, as macOS draws it.
    Suite("arm-writeapp", ["python3", "tools/run_writeapp.py", ARM]),
    Suite("x86-writeapp", ["python3", "tools/run_writeapp.py", X86], x86=True),
    # **Its outline** (R4). Its control is `--still`.
    Suite("x86-writeoutline", ["python3", "tools/run_writeoutline.py", X86], x86=True),
    Suite("x86-writelink", ["python3", "tools/run_writelink.py", X86], x86=True),
    Suite("x86-writetext", ["python3", "tools/run_writetext.py", X86], x86=True),
    Suite("x86-writenote", ["python3", "tools/run_writenote.py", X86], x86=True),
    Suite("x86-writesection", ["python3", "tools/run_writesection.py", X86], x86=True),
    Suite("x86-writestyles", ["python3", "tools/run_writestyles.py", X86], x86=True),
    Suite("x86-writehead", ["python3", "tools/run_writehead.py", X86], x86=True),
    Suite("x86-editor", ["python3", "tools/run_editor.py", X86], x86=True),
    Suite("x86-fieldselect", ["python3", "tools/run_fieldselect.py", X86], x86=True),

    # **Kosmos IDE's window** (`roadmap.md` 6n, step 2): a file opened in
    # the code look, Tab kept to indent, saved, the project remembered and a
    # tab closed - typed at through QEMU's keyboard, on both boards.
    Suite("arm-ide", ["python3", "tools/run_ide.py", ARM]),
    Suite("x86-ide", ["python3", "tools/run_ide.py", X86], x86=True),

    # **Cafesa3D's Script panel** (`roadmap.md` 4l, 6n step 6): the IDE's
    # editor in Cafesa3D's own pixels, a script run, an error on its line,
    # a loop without end stopped by its budget. A suite of its own rather
    # than more of `cafesa3d`, which is the gate's longest already.
    # **Programs from a file** (`docs/elf.md` step 4): a program run in the
    # image beside it, whose kit the system's image has not got, and two
    # broken images refused with the reader's sentences.
    Suite("arm-loader", ["python3", "tools/run_loader.py", ARM,
                         "build/user-test/apps"]),
    Suite("arm-syscalls", ["python3", "tools/run_syscalls.py", ARM,
                           "build/user-test/apps"]),
    Suite("x86-syscalls", ["python3", "tools/run_syscalls.py", X86,
                           "build/user-x86_64-test/apps"], x86=True),
    Suite("x86-careful", ["python3", "tools/run_setaside.py", X86, "--careful"], x86=True),
    # Random requests to every server, and rings a program lies in
    # (`docs/security.md` X2).
    Suite("x86-protocols-1", ["python3", "tools/run_protocols.py", X86, "--part", "1"], x86=True),
    Suite("x86-protocols-2", ["python3", "tools/run_protocols.py", X86, "--part", "2"], x86=True),
    Suite("x86-loader", ["python3", "tools/run_loader.py", X86,
                         "build/user-x86_64-test/apps"], x86=True),

    # **ICU** (`docs/w4.md` W4b): `icutest.elf`, ICU and its data in one
    # image, normalising, collating, breaking words and formatting numbers
    # in several locales - held to what the same file says on this Mac
    # against the same ICU built natively.
    Suite("arm-icu", ["python3", "tools/run_icu.py", ARM, "build/user-test/apps"],
          watch=library("tools/run_icu.py", "tools/icu_build.py", "user/kits/icutest")),
    Suite("x86-icu", ["python3", "tools/run_icu.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_icu.py", "tools/icu_build.py", "user/kits/icutest")),

    # **WTF** (`docs/w4.md` W4c): `wtftest.elf`, WebKit's foundation with
    # bmalloc, ICU and the C++ runtimes - its strings, a hash map, threads,
    # a thread stopped by Nebula and its registers read, the run loop with
    # a timer, a thread's own rounding and files through std::filesystem.
    Suite("arm-wtf", ["python3", "tools/run_wtf.py", ARM, "build/user-test/apps"],
          watch=library("tools/run_wtf.py", "user/kits/wtftest", *WEBKIT)),
    Suite("x86-wtf", ["python3", "tools/run_wtf.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_wtf.py", "user/kits/wtftest", *WEBKIT)),

    # **LLVM** (`docs/gpu3d.md` G1): `llvmtest.elf`, its libraries in one
    # image - a function compiled at run time by the ORC JIT and called with
    # a number chosen then, one in floating point, and the same module
    # written as an object for the other processor. x86-64 only, as every
    # suite but the sandboxes' is for now.
    Suite("x86-llvm", ["python3", "tools/run_llvm.py", X86,
                       "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_llvm.py", "user/kits/llvmtest", *LLVM)),

    # **Mesa** (`docs/gpu3d.md` G1): `mesatest.elf`, Mesa's `util`, NIR and
    # SPIR-V libraries in one image - a compute shader built with NIR's
    # builder from three numbers chosen here, folded by NIR's passes to the
    # constant this side computes, printed into a stream in memory, and
    # serialized and read back to print the same.
    Suite("x86-mesa", ["python3", "tools/run_mesa.py", X86,
                       "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_mesa.py", "user/kits/mesatest", *MESA)),

    # **Vulkan** (`docs/gpu3d.md` G2): `vulkantest.elf`, `lavapipe` on
    # llvmpipe and LLVM's JIT with no loader - a triangle whose corners and
    # colour are chosen here, drawn into an image and read back as a mask,
    # every pixel held to edge functions this side computes; and since G3
    # the textured cube in a window through VK_KOSMOS_surface, found on the
    # screen - so it stands on the Window Kit and the window manager too.
    Suite("x86-vulkan", ["python3", "tools/run_vulkan.py", X86,
                         "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_vulkan.py", "user/kits/vulkantest", "user/kits/vulkan",
                        "user/kits/window", *K3D_VK,
                        "user/lib/wm", "user/lib/wmproto.lua", *MESA)),

    # **The 3D Kit on Vulkan** (`docs/flight.md` F3b): `k3d_vk.c`, the
    # renderer Flight's terrain is drawn by, in `vulkantest.elf` - a scene of
    # boxes under a sun, a sky and haze, chosen here, every pixel held to a
    # ray this side casts through its centre.
    Suite("x86-k3d-vulkan", ["python3", "tools/run_k3dvk.py", X86,
                             "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_k3dvk.py", "user/kits/vulkantest", "user/kits/vulkan",
                        *K3D_VK, *MESA)),

    # **The ground on Vulkan** (`docs/flight.md` F4b): the terrain's chunks
    # for an eye 2500 m up, each its mesh over a tilted plane and imagery
    # this side can work out anywhere, drawn by `k3d_vk.c` - every pixel
    # held to a ray through the plane and the chunk the guest said holds it.
    Suite("x86-k3d-ground", ["python3", "tools/run_k3dground.py", X86,
                             "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_k3dground.py", "tools/run_k3dvk.py",
                        "user/kits/vulkantest", "user/kits/vulkan", "user/kits/map/mercator.c",
                        *K3D_VK, *MESA)),

    # **Quake III Arena** (`docs/quake3e.md` Q2-Q3): Quake3e installed in
    # /Home, opened on the desktop, its renderer on Vulkan in a Kosmos
    # window and its user interface the native one compiled into the image,
    # over a pak the suite makes - the game's own is not in the tree.
    Suite("x86-quake3", ["python3", "tools/run_quake3.py", X86,
                         "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_quake3.py", "user/installed/Quake3", "user/kits/vulkan",
                        "user/kits/window", "user/bin/programs/wm.lua", "tools/upstream.py",
                        *MESA)),

    # **The Radio library, heard** (F9): a station on this Mac - a tone as
    # MP3, sent with no end - tuned through a redirect by `radio` over
    # Telnet, its sound counted in the WAV QEMU's HD Audio card wrote, and
    # asked again after the station hangs up.
    Suite("x86-radio", ["python3", "tools/run_radio.py", X86], x86=True,
          watch=library("tools/run_radio.py", "user/lib/radio.lua", "user/lib/stations.lua", "user/bin/programs/radio.lua",
                        "user/lib/http.lua", "user/lib/netstream.lua", "user/lib/regions.lua",
                        "user/lib/audio.lua", "user/kits/network", "user/kits/playback",
                        "user/kits/tls", "user/servers/audio.c", "user/drivers",
                        "user/bin/programs/telnetd.lua")),

    # **A path over a city** (`docs/flight.md` F4c): `k3dvk.elf`, the 3D
    # Kit's door for Lua - a window drawn by Vulkan and a
    # terrain fed the tiles it asks for, frame after frame along a fixed
    # path - the last frame found on the screen and held to a ray.
    Suite("x86-flightpath", ["python3", "tools/run_flightpath.py", X86,
                             "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_flightpath.py", "tools/run_k3dground.py",
                        "tools/run_k3dvk.py", "user/kits/3d/k3d_vk_kosmos.c",
                        "user/kits/vulkan", "user/kits/map/mercator.c",
                        "user/kits/map/elevation.c", "user/kits/window", "user/lib/wm",
                        *K3D_VK, *MESA)),

    # **Intel's Vulkan driver** (`docs/gpu3d.md` G7a): `anvtest.elf`, anv
    # with Kosmos's kernel-driver type and Intel's compiler under it - no
    # device under QEMU and no error for it, and a SPIR-V compute shader
    # compiled to the HD 530's Gen9 instructions in a Kosmos process.
    Suite("x86-anv", ["python3", "tools/run_anv.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_anv.py", "user/kits/anvtest", "user/kits/vulkantest",
                        "user/kits/vulkan", "user/kits/gpu", *K3D_VK, *MESA)),

    # **Khronos's conformance suite** (`docs/gpu3d.md` G2, `testing.md`
    # 18.926): `vkcts.elf`, dEQP-VK's `info` and `api` groups from
    # VK-GL-CTS with lavapipe - a minute of its cases, each judged by the
    # suite itself, none allowed to fail or lose the device.
    # Left out with 3D work until after Release 1: `VKCTS=1` builds and runs it.
    *([] if not os.environ.get("VKCTS") else [
    Suite("x86-vulkan-cts", ["python3", "tools/run_vkcts.py", X86,
                             "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_vkcts.py", "user/kits/vkcts", "tools/cts_build.py",
                        "tools/cxx_source.py", *MESA))]),

    # **JavaScriptCore** (`docs/w4.md` W4d): `jsc.elf`, WebKit's engine with
    # its interpreter, driven through its C API - a script using closures,
    # classes, generators, a Proxy, a regular expression, Intl, a BigInt,
    # the maths library, the collector and `async`, and a script that throws.
    Suite("arm-jsc", ["python3", "tools/run_jsc.py", ARM, "build/user-test/apps"],
          watch=library("tools/run_jsc.py", "user/installed/JSC", *WEBKIT)),
    Suite("x86-jsc", ["python3", "tools/run_jsc.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_jsc.py", "user/installed/JSC", *WEBKIT)),

    # **W5a's pictures** (`docs/w5.md`): `picturetest.elf`, zlib, libpng,
    # libjpeg-turbo and libwebp given every test picture their releases
    # ship - decoded, encoded, broken files refused - held line for line to
    # the same file on this Mac against the same releases built natively.
    Suite("arm-pictures", ["python3", "tools/run_pictures.py", ARM,
                           "build/user-test/apps"],
          watch=library("tools/run_pictures.py", "user/kits/picturetest", *W5)),
    Suite("x86-pictures", ["python3", "tools/run_pictures.py", X86,
                           "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_pictures.py", "user/kits/picturetest", *W5)),

    # **W5f's formats** (`docs/w5.md`): `formattest.elf`, Brotli's own test
    # files, the repository's fonts as WOFF2, and libavif's own pictures
    # through dav1d - every line held to this Mac's, x86-64's to an Intel
    # one under Rosetta, since libavif's deep colour is floating point.
    Suite("arm-formats", ["python3", "tools/run_formats.py", ARM,
                          "build/user-test/apps"],
          watch=library("tools/run_formats.py", "user/kits/formattest", *W5)),
    Suite("x86-formats", ["python3", "tools/run_formats.py", X86,
                          "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_formats.py", "user/kits/formattest", *W5)),

    # **The Media Kit** (`docs/media.md` M1): `mediatest.elf`, films and
    # songs in every container and codec the kit reads, made here by
    # Homebrew's FFmpeg - every line held to this Mac's build of the same
    # test, and every picture stream to `ffmpeg -f framemd5`.
    Suite("arm-mediakit", ["python3", "tools/run_mediakit.py", ARM,
                           "build/user-test/apps"],
          watch=library("tools/run_mediakit.py", "user/kits/media", "user/kits/mediatest",
                        *W5)),
    Suite("x86-mediakit", ["python3", "tools/run_mediakit.py", X86,
                           "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_mediakit.py", "user/kits/media", "user/kits/mediatest",
                        *W5)),

    # **W5b's text** (`docs/w5.md`): `texttest.elf`, HarfBuzz given its own
    # shaping suite - 7,761 cases, each held to the glyphs it expects, as
    # `run-tests.py` holds them - and FreeType every font that suite ships,
    # every line held to the same file on this Mac.
    Suite("arm-text", ["python3", "tools/run_text.py", ARM, "build/user-test/apps"],
          watch=library("tools/run_text.py", "user/kits/texttest", *W5)),
    Suite("x86-text", ["python3", "tools/run_text.py", X86,
                       "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_text.py", "user/kits/texttest", *W5)),

    # **W5c's SQLite** (`docs/w5.md`): `sqltest.elf`, SQLite's own
    # `fuzzcheck` over its eight fuzz databases, `speedtest1 --verify` in
    # /Home with its hash held to this Mac's, the lock between two
    # connections and after a program that was ended, and rows written in one boot read in the next.
    Suite("arm-sql", ["python3", "tools/run_sql.py", ARM, "build/user-test/apps"],
          watch=library("tools/run_sql.py", "user/kits/sqltest", "user/servers/diskfs.c",
                        "user/servers/filelock.c", *W5)),
    Suite("x86-sql", ["python3", "tools/run_sql.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_sql.py", "user/kits/sqltest", "user/servers/diskfs.c",
                        "user/servers/filelock.c", *W5)),

    # **W5c's libxml2 and libpsl** (`docs/w5.md`): libxml2's `runtest`
    # over its own test and result trees, every section's count held to
    # this Mac's; libpsl's five tests, every count held to this Mac's.
    Suite("arm-xml", ["python3", "tools/run_xml.py", ARM, "build/user-test/apps"],
          watch=library("tools/run_xml.py", "user/kits/xmltest", *W5)),
    Suite("x86-xml", ["python3", "tools/run_xml.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_xml.py", "user/kits/xmltest", *W5)),

    # **W5d's curl** (`docs/w5.md`): its own program in the guest fetching
    # from HTTPS servers on this Mac - plain, gzip'd, chunked, redirected,
    # cookies held to the public suffix list, three certificates refused,
    # 8 MB - every command held to the same program built for this Mac.
    Suite("arm-curl", ["python3", "tools/run_curl.py", ARM, "build/user-test/apps"],
          watch=library("tools/run_curl.py", "tools/run_tls.py", "tools/h2serve.js",
                        "user/kits/curltest", *W5)),
    Suite("x86-curl", ["python3", "tools/run_curl.py", X86,
                       "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_curl.py", "tools/run_tls.py", "tools/h2serve.js",
                        "user/kits/curltest", *W5)),

    # **W5e's Skia** (`docs/w5.md`): `skiatest.elf`, Skia as WebKit carries
    # it drawing eight scenes - paths, gradients, text through FreeType,
    # pictures through its codecs, effects, a recording, another colour
    # space - every pixel held to the same file on this Mac, built for
    # x86-64 and run under Rosetta. x86 only until Skia is built for ARM
    # (`docs/roadmap.md`).
    Suite("x86-skia", ["python3", "tools/run_skia.py", X86,
                       "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_skia.py", "user/kits/skiatest", *WEBKIT, *W5)),

    # **W6b's WebCore** (`docs/w6.md`): `webcoretest.elf`, WebCore as
    # WebKit's Kosmos port with no window and no GPU, laying out WebKit's
    # own LayoutTests - CSS 2.1's of the initial containing block - every
    # render tree held line for line to the test's `-expected.txt`, the one
    # file every port is held to (Diego's decision 2A). And W6c's: each page
    # painted through Skia into a surface, pixel for pixel as GTK's port
    # paints it.
    Suite("x86-webcore", ["python3", "tools/run_webcore.py", X86,
                          "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_webcore.py", "tools/pngread.py", "user/kits/webcoretest",
                        "user/kits/egl", "user/kits/skiatest/skia_defines.h",
                        "tools/gles_unreached.py",
                        *WEBKIT, *W5)),
    Suite("arm-webcore", ["python3", "tools/run_webcore.py", ARM,
                          "build/user-test/apps"],
          watch=library("tools/run_webcore.py", "tools/pngread.py", "user/kits/webcoretest",
                        "user/kits/egl", "user/kits/skiatest/skia_defines.h",
                        "tools/gles_unreached.py",
                        *WEBKIT, *W5)),

    # **W7a's WebKit2** (`docs/w7.md`): `webkit2test.elf`, a UI process
    # with no window that starts a web process and a network process - the
    # same image in its roles - loads W6c's pages in them and paints the
    # picture it is sent, pixel for pixel as GTK's port does; and a web
    # process ended halfway, said, and the page loaded again in a new one.
    Suite("x86-webkit2", ["python3", "tools/run_webkit2.py", X86,
                          "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_webkit2.py", "tools/pngread.py", "user/kits/webkit2test",
                        "user/kits/egl", "tools/gles_unreached.py",
                        *WEBKIT, *W5)),
    Suite("arm-webkit2", ["python3", "tools/run_webkit2.py", ARM,
                          "build/user-test/apps"],
          watch=library("tools/run_webkit2.py", "tools/pngread.py", "user/kits/webkit2test",
                        "user/kits/egl", "tools/gles_unreached.py",
                        *WEBKIT, *W5)),

    # **W7b's pages from the network** (`docs/w7.md`): the same UI process
    # loads WebKit's WOFF2 and AVIF reference tests by URL from a server on
    # this Mac, through the network process, curl and the Network Kit; each
    # page must paint as its reference, and every font and picture must
    # have been asked for.
    Suite("x86-sites", ["python3", "tools/run_sites.py", X86,
                        "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_sites.py", "tools/pngread.py", "user/kits/webkit2test",
                        "user/kits/egl", "user/kits/network", "user/servers/net.c",
                        *WEBKIT, *W5)),

    # **W7c's window** (`docs/w7.md`): JetSki opened from the shell, a page
    # from a server on this Mac painted below its address field.
    Suite("x86-jetski", ["python3", "tools/run_jetski.py", X86,
                         "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_jetski.py", "user/installed/JetSki", "user/kits/webkit", "user/lib",
                        "user/bin/programs/wm.lua", "user/kits/gfx", "user/kits/egl",
                        "user/servers/net.c", *WEBKIT, *W5)),
    Suite("arm-jetski", ["python3", "tools/run_jetski.py", ARM,
                         "build/user-test/apps"],
          watch=library("tools/run_jetski.py", "user/installed/JetSki", "user/kits/webkit", "user/lib",
                        "user/bin/programs/wm.lua", "user/kits/gfx", "user/kits/egl",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **JetSki's memory** (`roadmap.md`, *A daily driver* 5): opened and
    # closed three times with every WebKit process gone and the pages back,
    # then the machine made short and every process answering the pressure.
    Suite("x86-jetski-memory", ["python3", "tools/run_jetski_memory.py", X86,
                                "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_jetski_memory.py", "user/installed/JetSki", "user/kits/webkit",
                        "user/lib", "user/bin/programs/wm.lua", "runtime/libc/malloc.c",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **JetSki's session** (`docs/webkit.md`, *A day's browsing, finished*):
    # a tab with a page ahead of it, the window closed, and JetSki opened
    # again on the tabs it had - its back and forward as they were.
    Suite("x86-jetski-session", ["python3", "tools/run_jetski_session.py", X86,
                                 "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_jetski_session.py", "tools/jetski_session_probe.lua",
                        "user/installed/JetSki", "user/kits/webkit", "user/lib",
                        "user/bin/programs/wm.lua", "user/servers/net.c", *WEBKIT, *W5)),

    # **JetSki sharp at the desktop's scales** (`docs/ui.md` 16.18): stripes
    # one pixel of the screen wide at 100, 125 and 150%. `=stretched` must
    # fail it.
    Suite("x86-jetski-scaled", ["python3", "tools/run_jetski_scaled.py", X86,
                                "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_jetski_scaled.py", "user/installed/JetSki", "user/kits/webkit",
                        "user/lib", "user/bin/programs/wm.lua", "user/servers/net.c", *WEBKIT, *W5)),

    # **JetSki's start page and Settings** (`docs/webkit.md`, *The start
    # page* and *Settings*): the favorites seeded and shown as tiles, one
    # added, opened and removed, History cleared, a site's allowance taken
    # back - and the disk read after. `=noclear` and `=noseed` must fail it.
    Suite("x86-jetski-settings", ["python3", "tools/run_jetski_settings.py", X86,
                                  "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_jetski_settings.py", "user/installed/JetSki",
                        "user/kits/webkit", "user/lib", "user/bin/programs/wm.lua",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **JetSki's padlock** (`docs/padlock.html`): pages over HTTPS with a
    # certificate refused, opened anyway, checked, out of its dates, and
    # over plain HTTP, and what JetSki's address field says of each.
    Suite("x86-padlock", ["python3", "tools/run_padlock.py", X86,
                          "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_padlock.py", "tools/run_tls.py", "user/installed/JetSki",
                        "user/kits/webkit", "user/lib", "user/kits/network",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **The filter lists** (`docs/adblock.md` B5, B6): one fetched at the
    # prompt and by Update Now, a person's own filters over every list, and
    # blocking off everywhere, by what a page asks this Mac for.
    Suite("x86-filterlists", ["python3", "tools/run_filterlists.py", X86,
                              "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_filterlists.py", "user/installed/JetSki",
                        "user/bin/programs/filters.lua", "user/kits/webkit", "user/lib",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **JetSki's private window** (`docs/private.md` P1): a page that leaves
    # a cookie, storage and history in a private window, and none of it on
    # /Home's disk once the window closed - where an ordinary window's is.
    Suite("x86-private", ["python3", "tools/run_private.py", X86,
                          "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_private.py", "user/installed/JetSki",
                        "user/kits/webkit", "user/lib", "user/kits/network",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **Tracking protection** (`docs/private.md` P3, `adblock.md` B3): a
    # tracker on a second host kept out and its cookie refused, in an
    # ordinary window and a private one, the shield's switches as controls,
    # and a private window's Sec-GPC and DNT.
    Suite("x86-tracking", ["python3", "tools/run_tracking.py", X86,
                           "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_tracking.py", "user/installed/JetSki",
                        "user/kits/webkit", "user/lib", "user/kits/network",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **JetSki's cookies** (`docs/adblock.md` B5): listed by site, removed one
    # by one and by kind, a site starred, and at the close the starred site's
    # alone left on the disk.
    Suite("x86-cookies", ["python3", "tools/run_cookies.py", X86,
                          "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_cookies.py", "tools/run_tracking.py", "user/installed/JetSki",
                        "user/kits/webkit", "user/lib", "user/kits/network",
                        "user/servers/net.c", *WEBKIT, *W5)),

    # **Keys in a web page** (`docs/keys.md` K6): down and up as they are
    # pressed and let go, repeats, places on a Latin American keyboard, and
    # Return in a box of several lines.
    Suite("x86-webkeys", ["python3", "tools/run_webkeys.py", X86,
                          "build/user-x86_64-test/apps"], x86=True,
          watch=library("tools/run_webkeys.py", "tools/run_tracking.py", "user/installed/JetSki",
                        "user/kits/webkit", "user/lib", "user/kits/keymap", "user/kits/console",
                        "user/bin/programs/wm.lua", *WEBKIT, *W5)),
    Suite("arm-webkeys", ["python3", "tools/run_webkeys.py", ARM,
                          "build/user-test/apps"],
          watch=library("tools/run_webkeys.py", "tools/run_tracking.py", "user/installed/JetSki",
                        "user/kits/webkit", "user/lib", "user/kits/keymap", "user/kits/console",
                        "user/bin/programs/wm.lua", *WEBKIT, *W5)),

    # **W5d's OpenSSL** (`docs/w5.md`): its own `evp_test` over every
    # vector file, `bntest` and `sslapitest` over its test certificates,
    # each run's results held line for line to this Mac's. In three parts
    # that run side by side - the vectors, the two SLH-DSA files that are
    # most of the time, and the big numbers with TLS.
    Suite("arm-ssl-evp", ["env", "KOSMOS_SSL_PART=evp", "python3", "tools/run_ssl.py", ARM,
                      "build/user-test/apps"],
          watch=SSL),
    Suite("x86-ssl-evp", ["env", "KOSMOS_SSL_PART=evp", "python3", "tools/run_ssl.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=SSL),
    Suite("arm-ssl-slow", ["env", "KOSMOS_SSL_PART=slow", "python3", "tools/run_ssl.py", ARM,
                      "build/user-test/apps"],
          watch=SSL),
    Suite("x86-ssl-slow", ["env", "KOSMOS_SSL_PART=slow", "python3", "tools/run_ssl.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=SSL),
    Suite("arm-ssl", ["env", "KOSMOS_SSL_PART=ssl", "python3", "tools/run_ssl.py", ARM,
                      "build/user-test/apps"],
          watch=SSL),
    Suite("x86-ssl", ["env", "KOSMOS_SSL_PART=ssl", "python3", "tools/run_ssl.py", X86,
                      "build/user-x86_64-test/apps"], x86=True,
          watch=SSL),

    # **The same, with TinyCC's image** (`docs/tinycc.md`, C1): the loader's
    # test kit compiled and linked by TinyCC against the lean userland, in
    # `apps-tcc/` beside GCC's - a program run in it, its kit answering 42.
    Suite("arm-tcc", ["python3", "tools/run_loader.py", ARM,
                      "build/user-test/apps-tcc"]),
    Suite("x86-tcc", ["python3", "tools/run_loader.py", X86,
                      "build/user-x86_64-test/apps-tcc"], x86=True),

    # **C compiled inside Kosmos** (C3): the C Kit builds `apptest.c` in the
    # machine from the developer files into `build/apptest.elf`, a program in
    # it is answered 42, a broken file is one problem at its line, and a pack
    # from another build is refused.
    Suite("arm-tcc-2", ["python3", "tools/run_tcc.py", ARM, "build/user-test/developer"]),
    Suite("x86-tcc-2", ["python3", "tools/run_tcc.py", X86,
                        "build/user-x86_64-test/developer"], x86=True),
    Suite("arm-script", ["python3", "tools/run_script.py", ARM]),
    Suite("x86-script", ["python3", "tools/run_script.py", X86], x86=True),

    # **A film's sound, heard** (`roadmap.md` 4e): a film whose sound is an
    # AAC conformance stream's first three seconds, played through
    # `/Kosmos/Libraries/video.lua` with QEMU recording what came out - every sample
    # within one step of FFmpeg's reference, the film's clock the sound's,
    # and paused and sought. Both boards: virtio-sound and HDA, and the AAC
    # decoder's floats on each.
    Suite("arm-film", ["python3", "tools/run_film.py", ARM, "build/user-test/apps"]),
    Suite("x86-film", ["python3", "tools/run_film.py", X86,
                         "build/user-x86_64-test/apps"], x86=True),
    # **An NTFS stick at `/Drives`** (`docs/drives.md`, *NTFS*): the NTFS
    # server, `libntfs-3g` in `ntfs.elf` from the disk, reading a volume
    # made on this Mac - names as the volume spells them and found without
    # regard to case, no short names, the film into a region, a sparse
    # file's hole, forty names paged, BitLocker listed and not opened - and
    # a boot without the server, where the volume is listed and not read.
    Suite("x86-ntfs", ["python3", "tools/run_ntfs.py", X86,
                       "build/user-x86_64-test/apps"], x86=True),
    # **A Mac's drive at `/Drives`** (`docs/hfsplus.md` H2): an HFS+J volume
    # this Mac's hdiutil made, in an MBR partition of type 0xAF as the M700's
    # drive is, walked by `hfsplus_decode.c` in the drive server - names
    # composed and folded, the film into a region, a file past its eighth
    # piece - and a zeroed partition as its control.
    Suite("x86-hfsplus", ["python3", "tools/run_hfsplus.py", X86,
                          "build/user-x86_64-test/apps"], x86=True),
    # Sticks changed by Kosmos and read by the Mac (`docs/drivewrite.md`).
    Suite("x86-drivewrite", ["python3", "tools/run_drivewrite.py", X86], x86=True),
    # Copying, deleting and Eject in Tracker and Drives, on slow sticks.
    Suite("x86-sticktracker", ["python3", "tools/run_sticktracker.py", X86], x86=True),
    # Files copied, cut and pasted by the keys (`docs/clipboard.md` C5).
    Suite("x86-copyfiles", ["python3", "tools/run_copyfiles.py", X86], x86=True),
    # The new Music (`docs/player.md` P5), in media.elf from its disk: an
    # album of FLACs played and heard, its badges, the library's words, the
    # master muted - and its control, the queue never fed.
    Suite("x86-player", ["python3", "tools/run_player.py", X86,
                           "build/user-x86_64-test/apps"], x86=True),
    # Music's playlists and ratings (`docs/player.md` P8), by pointer and
    # keys, and what is left on the disk.
    Suite("x86-playlists", ["python3", "tools/run_playlists.py", X86,
                            "build/user-x86_64-test/apps"], x86=True),
    # A station added, played, paused and refused on Music's Radio page.
    Suite("x86-radiopage", ["python3", "tools/run_radiopage.py", X86,
                            "build/user-x86_64-test/apps"], x86=True),
    # Info on one song and on three, and the files left as they were.
    Suite("x86-info", ["python3", "tools/run_info.py", X86,
                       "build/user-x86_64-test/apps"], x86=True),
    # Genre, artist and album over the song list.
    Suite("x86-columns", ["python3", "tools/run_columns.py", X86,
                          "build/user-x86_64-test/apps"], x86=True),
    # Two tones measured in the recording, with a band cut and without.
    Suite("x86-equaliser", ["python3", "tools/run_equaliser.py", X86,
                            "build/user-x86_64-test/apps"], x86=True),
    # A USB speaker and the machine's own, chosen from Music's band and dots.
    Suite("x86-outputs", ["python3", "tools/run_outputs.py", X86,
                          "build/user-x86_64-test/apps"], x86=True),
    # What a USB speaker is sent, held to the files bit for bit.
    Suite("x86-player-exact", ["python3", "tools/run_playerexact.py", X86,
                               "build/user-x86_64-test/apps"], x86=True),
    # The panel that says what reached the speaker, held to what was changed.
    Suite("x86-signalpath", ["python3", "tools/run_signalpath.py", X86,
                             "build/user-x86_64-test/apps"], x86=True),
    # Crossfade on: an album's two songs joined, and another faded over them.
    Suite("x86-crossfade", ["python3", "tools/run_crossfade.py", X86,
                            "build/user-x86_64-test/apps"], x86=True),
    # Two songs with ReplayGain tags, measured in the recording.
    Suite("x86-evenvolume", ["python3", "tools/run_evenvolume.py", X86,
                             "build/user-x86_64-test/apps"], x86=True),
    # The window folded to the mini player, and the Deskbar's buttons.
    Suite("x86-miniplayer", ["python3", "tools/run_miniplayer.py", X86,
                             "build/user-x86_64-test/apps"], x86=True),
    # What plays next, arranged with a pointer while a song plays.
    Suite("x86-upnext", ["python3", "tools/run_upnext.py", X86,
                         "build/user-x86_64-test/apps"], x86=True),
    # **And with every core busy** (`docs/playback.md`, step 3): the Video
    # app's sound on the Playback Kit's thread in the audio band, under four
    # display-band spinners - on a quiet machine, as `arm-synth-load` is,
    # because the Mac holding the emulator off is not the scheduler's.
    Suite("x86-film-load", ["python3", "tools/run_film.py", X86,
                              "build/user-x86_64-test/apps", "--load"],
          alone=True, x86=True),

    # Cafesa3D, used as a person uses it (`roadmap.md` 4l): the still life,
    # a click in the view and in the Outliner, an eye, a drag, the wheel,
    # Wireframe and a view from the top - by the log and by the picture.
    # In two halves side by side since 1 October (`--part`): editing a scene,
    # and keeping and showing one - the gate's longest suite, at 341 s.
    Suite("arm-cafesa3d-1", ["python3", "tools/run_cafesa3d.py", ARM, "--part", "1"]),
    Suite("arm-cafesa3d-2", ["python3", "tools/run_cafesa3d.py", ARM, "--part", "2"]),
    Suite("x86-cafesa3d-1", ["python3", "tools/run_cafesa3d.py", X86, "--part", "1"],
          x86=True),
    Suite("x86-cafesa3d-2", ["python3", "tools/run_cafesa3d.py", X86, "--part", "2"],
          x86=True),

    # A frame off the card and onto the wire, read back out of QEMU's own
    # capture - because nothing inside the guest can establish that one
    # left. And a second boot with no card, which is the branch every device
    # grant in init.lua carries a comment about getting wrong.
    Suite("arm-network", ["python3", "tools/run_network.py", ARM]),

    # And the second architecture, which until it had these proved nothing
    # that stayed proved: a staging kmain printed what it found and a person
    # read it. Skipped rather than failed where the cross compiler is not
    # installed - and said out loud, because a suite that quietly runs fewer
    # checks on one machine than another is worse than one that does not run
    # them at all.
    #
    # The choice is about *what is board-specific* rather than about coverage
    # for its own sake. `run_x86.py` boots it; `run_headless.py` asks whether
    # a machine with no display still reaches a prompt, which is the branch
    # every device grant carries a comment about; `run_disk.py` and
    # `run_network.py` are the two that go through a driver this board finds
    # over PCI rather than in a device-tree window. `run_interchange.py` and
    # `run_queries.py` are deliberately not here: their guest half is the
    # same filesystem `run_disk.py` exercises on this board, and their host
    # half boots nothing.
    Suite("x86-bin", ["build/host/test_efiboot", "build/x86_64/kosmos.bin"],
          x86=True),
    #
    # `run_x86.py` is some thirty machines, one after another - three and a
    # quarter minutes alone - so it runs as four groups of its parts, each a
    # machine of its own, side by side (`--parts`).
    Suite("x86-core", ["python3", "tools/run_x86.py", X86, "--parts",
                       "core,power_button,battery,ethernet,ethernet_unsent,"
                       "ethernet_pch,restart,notifications"],
          x86=True),
    Suite("x86-storage", ["python3", "tools/run_x86.py", X86, "--parts",
                          "storage,memdisk,memory,memory_home,identity,firmware,"
                          "machine_report,settings_text"],
          x86=True),

    # **The HDA sessions on a quiet machine**: `audiolag` measures the ring
    # against the wall, and on 18 September it underran with five other
    # machines running - "worst write 33216 us" - and passed alone, twice.
    # That run is the evidence the note above says to wait for.
    Suite("x86-sound", ["python3", "tools/run_x86.py", X86, "--parts",
                        "sound,sound_slow_codec,sound_eapd,synth_start,"
                        "audio_restart,audio_clock"],
          alone=True, x86=True),
    Suite("x86-usb-1", ["python3", "tools/run_x86.py", X86, "--parts",
                        "usb,usb_blocks,usb_diskbench,usb_home,"
                        "usb_second_stick,usb_home_late,usb_ethernet,usb_replug,usb_slow_stick,"
                        "usb_stack"],
          x86=True),
    Suite("x86-usb-2", ["python3", "tools/run_x86.py", X86, "--parts",
                        "usb_home_named,usb_sandboxes,usb_models,usb_home_large,usb_drives,usb_exfat,"
                        "usb_flush_refused,"
                        "cmdline_long,usb_hotplug,usb_mouse,usb_mouse_recovers,usb_hub,"
                        "usb_keyboard,usb_list,usb_list_none,usb_audio,"
                        "pointer"],
          x86=True),
    # Keys made into text by the console, not by Nebula (docs/keys.md, K2):
    # typed on the PS/2 keyboard through QEMU's monitor, Shift and Control
    # and the key beside the left Shift, and a held key repeated; and
    # Latin American chosen at the prompt and typed, dead keys and all (K3).
    Suite("x86-keys", ["python3", "tools/run_x86.py", X86, "--parts", "keys_ps2,keys_latam"],
          x86=True),
    # The USB speaker's parts, out of x86-usb-2 when U10c added a fifth
    # (testing.md 18.1010): what it plays, chosen, the Mixer, and streams
    # in formats of their own; and the speaker's setting following the best
    # stream (U10d), whether each is heard bit for bit (U10e), and that it is (U10f).
    Suite("x86-usb-3", ["python3", "tools/run_x86.py", X86, "--parts",
                        "usb_audio_held,usb_audio_tone,usb_audio_play,usb_audio_choose,usb_audio_mixer,"
                        "usb_audio_format,usb_audio_switch,usb_audio_exact,usb_audio_exact_bits"],
          x86=True),
    # The clocks a PC does not state, measured with QEMU stopped as they
    # are - what a Mac running this whole gate did by accident on 25
    # September, and got a TSC at 4.8 times its speed.
    Suite("x86-timer", ["python3", "tools/run_timer.py", X86], x86=True),
    Suite("x86-headless", ["python3", "tools/run_headless.py", X86], x86=True),
    Suite("x86-disk", ["python3", "tools/run_disk.py", X86], x86=True),
    Suite("x86-network", ["python3", "tools/run_network.py", X86], x86=True),
    Suite("x86-heapback", ["python3", "tools/run_heapback.py", X86], x86=True),

    # **`run_uefi.py` is the one that boots the way a machine will**, and it
    # is here because everything above it goes through QEMU's `-kernel`,
    # which is not a loader. It reads the multiboot header, copies the image
    # in and jumps - and it does not answer the video request, so the path a
    # laptop depends on entirely had never run while fourteen host checks on
    # the decision all passed. Three faults were hiding behind that and none
    # was a driver.
    #
    # It also checks the *screen* rather than the serial line, because a
    # machine whose framebuffer works stops talking to the serial line at
    # stage six. It boots a stick `mkusb_image.py` made with Kosmos's own
    # loader, which is the image `make usb` writes, with a 4 MB disk
    # `kfs.lua` made, so the loader's second look at a disk is checked as well
    # as its look at the kernel. And a second stick, whose kernel is zeros,
    # is booted to be refused: the loader's lines must be on the screen while
    # it waits for a key, drawn by the loader itself, because the ThinkPad's
    # firmware console showed nothing. And the first stick once more, with its
    # screen at 0x4000000000 where the ThinkPad's firmware puts it: the boot
    # log has to be on it by stage four, which on that machine it was not for
    # months. Skipped where OVMF is not installed, out loud.
    Suite("x86-uefi", ["python3", "tools/run_uefi.py",
                       "build/x86_64/kosmos-uefi.img",
                       "build/x86_64/kosmos-refusal.img",
                       "build/x86_64/kosmos-uefi-home.img",
                       "build/x86_64/kosmos-uefi-video.img"], x86=True),

    # Two Kosmoses on one stick, and the loader's choice between them.
    Suite("x86-places", ["python3", "tools/run_places.py", "build/x86_64/kosmos.bin",
                         "build/x86_64/BOOTX64.EFI"], x86=True),

    # And a new one taken from the desktop, as a person does.
    Suite("x86-update-window", ["python3", "tools/run_updatewin.py", "build/x86_64/kosmos.bin",
                                "build/x86_64/BOOTX64.EFI"], x86=True),

    # And the Kosmos running from it, putting a new one there.
    Suite("x86-update", ["python3", "tools/run_update.py", "build/x86_64/kosmos.bin",
                         "build/x86_64/BOOTX64.EFI"], x86=True),

    # A release that finds updates by itself (`docs/packages.md` P9).
    Suite("x86-autoupdate", ["python3", "tools/run_autoupdate.py", "build/x86_64/kosmos.bin",
                             "build/x86_64/BOOTX64.EFI"], x86=True),

    # **And booted over the network, as the M700 is from the Mac** (18.348):
    # OVMF's PXE fetches the loader from QEMU's own TFTP, the loader the
    # kernel beside it, and `/Home` is the stick on USB - which must not be
    # what boots.
    Suite("x86-netboot", ["python3", "tools/run_netboot.py",
                          "build/x86_64/netboot-test",
                          "build/x86_64/kosmos-uefi-home.img"], x86=True),

    # `test_stickcheck.py` streams that stick, with faults put where mtools
    # says they are, into the check `mkusb.sh` runs on every stick it writes:
    # damage named where it is, and a mount's bookkeeping told apart from it.
    Suite("x86-stickcheck", ["python3", "tools/test_stickcheck.py",
                             "build/x86_64/kosmos-uefi.img", X86,
                             "build/x86_64/kosmos-uefi-home.img"], x86=True),

    # And `run_tests.py` on this board too, which ran on one board for as
    # long as there were two: the 0.9.0 review found it and could not fix it
    # in a line - the suite was written in AArch64 assembly in thirty-five
    # places, exited through ARM semihosting, and ran two hand-written
    # AArch64 blobs at EL0. The few that do not run here are about AArch64
    # itself rather than the kernel: stepping ELR past a faulting
    # instruction, execution resuming after one, SPSel, and the lazy-FP
    # mechanism being disarmed until something wants it. Nothing is skipped
    # for being inconvenient.
    Suite("x86-kernel", ["python3", "tools/run_tests.py", X86_TEST,
                         "--timeout", "90"], x86=True),

    # The media engine under Music, held to what it sounds like: a tone
    # played, sought and finished, counted in the WAV QEMU wrote - and the
    # sound keeping real time. It shares the machine with the others: a run
    # it fails because of them is the evidence for giving it a quiet one.
    Suite("arm-media", ["python3", "tools/run_media.py", ARM]),
    # The Synth Kit's thread, heard: Groove's sound (6zh). The ARM harness
    # has the sound device; x86's is the HD Audio suite's.
    Suite("arm-synth", ["python3", "tools/run_synth.py", ARM]),
    # **Groove under heavy load, on a quiet machine** (4i step c): six
    # spinners in the display band, and neither the sound thread nor the
    # audio server may be away longer than the device holds. Shared, the Mac
    # held the machine off its processors for 38 ms; alone, 9 to 14 - the
    # evidence the note at the top says to wait for.
    Suite("arm-synth-load", ["python3", "tools/run_synth.py", ARM, "--load"],
          alone=True),
    # More windows than one message can list: twenty Calculators and the
    # Deskbar, and `tile` arranging every one from the list in pages (6zp).
    Suite("arm-windows", ["python3", "tools/run_windows.py", ARM]),
    Suite("x86-windows", ["python3", "tools/run_windows.py", X86], x86=True),
    # **The media graph in the audio server** (`docs/mediagraph.md` G2, G3):
    # an EQ and a limiter on the mix, a wire taken out, and with no graph
    # made the machine sounds as it did, bit for bit.
    # **GIF and WebP in the machine** (`docs/pictures.md`): the image links
    # the decoders and `gfx.picture` reaches them - pixels to the Mac's.
    Suite("x86-gifwebp", ["python3", "tools/run_gifwebp.py", X86], x86=True),
    Suite("x86-mediagraph", ["python3", "tools/run_mediagraph.py", X86], x86=True),
    # One window polling every tick, as a busy Terminal does: answered at
    # the tick, and the window manager and the console well under one
    # processor - they held all of one on the M700, 2 October (18.345).
    Suite("arm-wmwait", ["python3", "tools/run_wmwait.py", ARM]),
    Suite("x86-wmwait", ["python3", "tools/run_wmwait.py", X86], x86=True),
    # `/Devices/midi` through its virtual keyboard (6zg, step b): from the
    # wait with no controller on ARM, and from the whole five-endpoint wait
    # on x86, which is given an xHCI for it.
    # One image at any screen size (6zt): three boots at sizes the image
    # was not built for, and one it cannot show.
    Suite("arm-fbsize", ["python3", "tools/run_fbsize.py", ARM]),
    Suite("x86-fbsize", ["python3", "tools/run_fbsize.py", X86], x86=True),
    Suite("arm-midi", ["python3", "tools/run_midi.py", ARM]),
    Suite("x86-midi", ["python3", "tools/run_midi.py", X86]),
    # The Bluetooth host stack, through its ring to `btsim` (`bluetooth.md`
    # B2): with a controller and without, as most suites boot.
    Suite("x86-bluetooth", ["python3", "tools/run_bluetooth.py", X86]),
    # The Bluetooth app (B7): Add with the digits, Forget after a question,
    # the switch - driven by the pointer, over btsim.
    Suite("x86-btapp", ["python3", "tools/run_btapp.py", X86]),
    Suite("x86-wifi", ["python3", "tools/run_wifi.py", X86]),
    # An open network's sign-in page (`docs/wifi.md` W9).
    Suite("x86-wifi-signin", ["python3", "tools/run_wifi.py", X86, "--signin"]),
    # The Intel radio's door (`docs/wifi.md` W8e): wifid over iwx, the
    # chip simulated, and a scan through it.
    Suite("x86-wifi-intel", ["python3", "tools/run_wifi.py", X86, "--intel"]),
    # Its firmware stops while a network is joined: the network stack goes
    # on answering, and the radio comes back.
    Suite("x86-wifi-stops", ["python3", "tools/run_wifi.py", X86, "--stops"]),
    Suite("x86-wifi-restarts", ["python3", "tools/run_wifi.py", X86, "--restarts"]),
    # Two radios (`docs/wifi.md`, *Every radio*): the USB driver's door and
    # the Intel driver's both handed to wifid, and the ready one used.
    Suite("x86-wifi-both", ["python3", "tools/run_wifi.py", X86, "--both"]),
    # Wi-Fi's window (`docs/wifi.md` W9a): Network's Wi-Fi page over
    # wifisim - joined, refused, remembered in the keyring, forgotten - and
    # the Deskbar's arcs and their list.
    Suite("x86-wifi-window", ["python3", "tools/run_wifi.py", X86, "--window"]),

    # The Game Kit's rasterizer against the portable one it was ported
    # from: every primitive, both ways, and all 368,640 pixels compared
    # with no tolerance. Nine hundred lines of numeric C are worth six to
    # eight times the speed only if they draw the same picture.
    #
    # **On both boards, and that is not duplication.** The rasterizer is
    # floating point all the way through - `atan2` and `acos` per pixel in
    # the sphere, a `pow` in the sun's limb darkening - and the two
    # machines reach that arithmetic differently: musl's libm compiled for
    # AArch64 against the same source compiled for x86-64, with different
    # register widths and a different compiler backend under it. Agreement
    # on one board says the port is right; agreement on both says the
    # arithmetic is portable, which is the claim a released binary makes.
    # Five seconds each.
    Suite("arm-game", ["python3", "tools/run_game.py", ARM]),
    Suite("x86-game", ["python3", "tools/run_game.py", X86], x86=True),
]

#
# **And the display harness on both boards**: what was drawn, the keyboard
# and the pointer, the desktop and its windows. One machine ran some forty
# phases one after another, 402 seconds on each board, which was most of
# the gate. So each board's phases run as four machines side by side
# (`--phases`), cut where the measured times come to about a hundred seconds
# apiece and in the harness's own order - so `programs by name` still comes
# at a bare prompt and `registry` still before the first window manager, as
# they say they must. The boot screen and the bars are checked in every part.
#
DISPLAY_PARTS = [
    ["keyboard", "programs by name", "latency", "window manager latency",
     "interrupt", "status_bar", "editor", "registry", "context", "widgets",
     "scripting", "idle", "direct", "3d", "terminal", "programs by file",
     "preferences", "file types", "compress"],
    ["log view", "text size", "window resize", "triangle", "repaints",
     "@@BOARD@@", "volume keys", "compositor budget", "corners", "shadow",
     "wheel", "drag order"],
    ["faces", "wallpapers", "direct menu", "super drag", "no title bar",
     "tabs", "appearance",
     "deskbar", "deskbar focus", "starting", "deskbar layers",
     "desktop",
     "places", "panel"],
    ["clipboard", "cpu split", "monitor", "camera", "reaped",
     "clicks", "graphical", "replicants", "window_manager", "drives app",
     "scale", "scale changed", "icon sizes"],

    # **Alone, and that is the point.** It is the only check that wants a
    # desktop on a machine nobody has told anything, and every other phase
    # here runs after the harness has pinned the faces its rows were
    # measured against. A desktop cannot be quit either, so the phase takes
    # the console with it - `run_screenshot.py` says the rest.
    ["default look"],
]

#
# The phases only one board runs, standing where a part says `@@BOARD@@`,
# and named once: the check below that every phase is in a part reads the
# same table, so a phase added here cannot be missing from there.
#
BOARD_OWN = {"arm": ["power button"],
             "x86": ["unknown keys", "power setting"]}

for board, image in (("arm", ARM), ("x86", X86)):
    own = ",".join(BOARD_OWN[board])

    for n, phases in enumerate(DISPLAY_PARTS, 1):
        cmd = ["python3", "tools/run_screenshot.py", image, "--phases",
               ",".join(own if ph == "@@BOARD@@" else ph for ph in phases)]

        if board == "arm" and n == 1:
            cmd += ["--png", "build/screenshot.png"]

        SUITES.append(Suite("%s-display-%d" % (board, n), cmd,
                            x86=(board == "x86")))

#
# **virtio-gpu, on both boards** (`roadmap.md` 4h a): the display that shows
# only what it is sent. The console's boot screen, Lua's bars, a terminal,
# the desktop and a wallpaper pixel for pixel - each on the screen only if
# whatever drew it said what it drew. ramfb, which every suite above uses,
# shows them all whether or not anybody did, which is why this one exists.
# Its controls: the kernel's flush sending nothing leaves the screen black,
# and the compositor's missing leaves windows that never appear.
#
for board, image in (("arm", ARM), ("x86", X86)):
    SUITES.append(Suite("%s-virtio-gpu" % board,
                        ["env", "KOSMOS_GPU=virtio", "python3",
                         "tools/run_screenshot.py", image, "--phases",
                         "keyboard,direct,terminal,wallpapers,desktop"],
                        x86=(board == "x86")))


# **No suite may hold the gate for ever.** On 25 September the host suite
# waited 72 minutes on a test run through Rosetta that the Mac had wedged -
# a process in an uninterruptible wait, beyond even SIGKILL - and the gate
# said nothing, because it waited on each suite with no limit at all. The
# budget for the whole gate is ten minutes (`CLAUDE.md`), so a suite past
# twelve has hung: its process group is killed, the gate stops waiting
# whether or not everything under it could be, and the log says why.
SUITE_LIMIT = 12 * 60

# **And a suite that has been timed is stopped at three times what it took
# last** (Diego, 23 November 2026: "im really annoyed of waiting so much for
# tests"), never under three minutes and never past twelve. `x86-usb-3`
# takes 155 s; hung, it held the gate for the whole twelve. A suite never
# timed keeps the twelve.
SUITE_FLOOR = 3 * 60
SUITE_TIMES = {}


def suite_limit(name):
    took = SUITE_TIMES.get(name)

    if not took:
        return SUITE_LIMIT

    return int(min(SUITE_LIMIT, max(SUITE_FLOOR, 3 * took)))


def reap(proc, limit):
    """A suite's exit code and the processor it and everything it waited
    for used, QEMU included (18.1008): `os.wait4` rather than `wait`, which
    says only when. A suite's seconds say how long it held a place in the
    gate; its processor says how much of the Mac it took, and a guest
    whose threads wait by spinning takes several cores while looking like
    one suite."""
    until = time.monotonic() + limit

    while True:
        pid, status, usage = os.wait4(proc.pid, os.WNOHANG)

        if pid == proc.pid:
            proc.returncode = os.waitstatus_to_exitcode(status)
            return proc.returncode, usage.ru_utime + usage.ru_stime

        if time.monotonic() > until:
            raise subprocess.TimeoutExpired(proc.args, limit)

        time.sleep(0.2)


def hvf_el2():
    """True on a Mac whose hypervisor gives a guest EL2: Apple silicon from M3."""
    try:
        brand = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"],
                               capture_output=True, text=True).stdout
    except OSError:
        return False

    found = re.match(r"Apple M(\d+)", brand)
    return found is not None and int(found.group(1)) >= 3


# **The sandboxes on this Mac's own cores** (Diego, 12 December 2026: "Its
# too slow to test now under pure emulation"): a suite whose machine is
# started at EL2 by `run_screenshot.virtualize` runs under Apple's
# hypervisor where it can give a guest EL2. `arm-sandbox` stays on TCG: its
# harness is `run_tests.py`, which keeps the emulator's timing. KOSMOS_HVF=0
# keeps every suite on TCG.
HVF_SUITES = hvf_el2() and os.environ.get("KOSMOS_HVF") != "0"

# The other ARM suites need no EL2, so any Apple silicon runs them this way.
HVF_ARM = (sys.platform == "darwin" and os.uname().machine == "arm64"
           and os.environ.get("KOSMOS_HVF") != "0")

# These measure time or a share of the processor, and were written for the
# emulator's pace.
EMULATED = {"arm-synth", "arm-synth-load", "arm-profile", "arm-film", "arm-sysmon"}

# ARM's part of an ordinary `make test`.
ARM_ALWAYS = {"arm-kernel", "arm-headless", "arm-diskwire", "arm-launch", "arm-jsc",
              "arm-webcore", "arm-jetski"}


def run(suite, lock, started):
    begin = time.monotonic()

    with open(suite.log, "wb") as out:
        # The suite's name, so its guests keep their whole serial lines
        # under build/gate/serial/ (`run_screenshot.Guest.close`): a flake
        # read from a suite's last 3000 characters is a flake not read.
        # Unbuffered, so a suite the gate kills has said what it had: its
        # log was the FAIL line alone, Python's buffer lost with it.
        env = dict(os.environ, KOSMOS_SUITE=suite.name, PYTHONUNBUFFERED="1")
        sandbox = suite.name.startswith("arm-sandbox")

        if suite.name.startswith("arm-") and suite.name not in EMULATED and (HVF_SUITES if sandbox else HVF_ARM):
            env["KOSMOS_HVF"] = "1"
        proc = subprocess.Popen(suite.cmd, cwd=ROOT, stdout=out,
                                stderr=subprocess.STDOUT,
                                start_new_session=True, env=env)

        try:
            limit = suite_limit(suite.name)
            suite.code, suite.cpu = reap(proc, limit)
        except subprocess.TimeoutExpired:
            # Asked first, so the suite says where it was and closes its
            # machines, which keeps their serial lines (`run_screenshot`).
            try:
                os.kill(proc.pid, signal.SIGTERM)
                reap(proc, 15)
            except (OSError, subprocess.TimeoutExpired):
                pass

            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                pass

            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                pass                    # something under it will not die

            out.write(b"\nFAIL: hung - no answer in %d s, three times what it took "
                      b"last or the most a suite may, and the gate stopped "
                      b"waiting for it\n" % limit)
            suite.code = -1

    suite.took = time.monotonic() - begin

    if suite.code == 0:
        waited = windows_that_waited(suite.name)

        # Said, and not yet failed: the first measurement (2 December 2026)
        # found nearly every window shown before its first frame, which is
        # one cause in the window manager or the kit and not sixty in the
        # windows. It fails again once that cause is fixed (`nowait.md` N1).
        if waited:
            with open(suite.log, "ab") as out:
                out.write(("\nNOTE: a window waited (docs/nowait.md N1): %s\n"
                           % "; ".join(waited)).encode())

    if suite.code != 0:
        suite.kept = keep_failed(suite)

    with lock:
        at = time.monotonic() - started
        print("%6.0fs  %s  %-16s %5.0fs%s" % (at, "PASS" if suite.code == 0
                                               else "FAIL", suite.name, suite.took,
                                               "  %5.0fs of processor" % suite.cpu
                                               if suite.cpu is not None else ""),
              flush=True)


FAILED = os.path.join(LOGS, "failed")


def suite_serial(suite, name):
    """Whether `name` in build/gate/serial/ is one of this suite's guests:
    `<suite>.log` or `<suite>-<n>.log`. Exactly, because a prefix is not a
    suite - `x86-film-` begins `x86-film-load-1.log` as well."""
    return re.fullmatch(re.escape(suite) + r"(-\d+)?\.log", name) is not None


# **A window that waits fails its suite** (`docs/nowait.md` N1, agreed
# 2 December 2026). The window manager already says when one did - shown
# before it had drawn, or not collecting its events - and nothing held a
# window to it. Read from every guest's serial line the suite kept
# (`run_screenshot.Guest.close`; a suite with a harness of its own keeps
# none, and is not held yet).
WAITED = re.compile(r"wm: (.+?) (shown before it had drawn|is not collecting its events)")

# What a suite makes wait on purpose - a window held to test the window
# manager's answer to one that waits - by suite, the windows' titles. Only
# those are let off; any other window in that suite still fails it.
WAITS_ON_PURPOSE = {
    "x86-shortcuts": {"Slow"},
}


def windows_that_waited(suite):
    """The windows that waited in this suite's guests, as "title (what)" -
    those it makes wait on purpose left out. Empty when none did."""
    serial = os.path.join(LOGS, "serial")
    allowed = WAITS_ON_PURPOSE.get(suite, set())
    out = []

    for name in sorted(os.listdir(serial)) if os.path.isdir(serial) else []:
        if not suite_serial(suite, name):
            continue

        try:
            with open(os.path.join(serial, name), errors="replace") as f:
                text = f.read()
        except OSError:
            continue

        for m in WAITED.finditer(text):
            title = re.sub(r"^\[[^\]]*\] ", "", m.group(1))
            what = "shown before drawing" if m.group(2).startswith("shown") else "events not collected"
            entry = "%s (%s)" % (title, what)

            if title not in allowed and entry not in out:
                out.append(entry)

    return out


def said_starved(suite):
    """Whether a failed suite's log says its machine was starved - `STARVED:`
    at the start of a line, with the evidence after it (`run_x86.Starved`)."""
    try:
        with open(suite.log, "rb") as f:
            return re.search(rb"(?m)^STARVED: ", f.read()) is not None
    except OSError:
        return False


def keep_failed(suite):
    """A failed suite's log, and its guests' serial lines, where no run
    overwrites them: `build/gate/failed/<version>-<when>-<suite>`.

    **A flake not kept is a flake not read.** `build/gate/<suite>.log` is the
    next gate's, so a suite that failed once under load and passed alone left
    only the summary's last thirty lines - and `arm-sandbox`'s deadline test
    printed what its receive answered and how long it took a hundred and
    twenty lines above them, twice, with nobody to read it (`testing.md`
    18.753)."""
    try:
        with open(os.path.join(ROOT, "VERSION")) as f:
            version = f.read().strip()
    except OSError:
        version = "unknown"

    stem = "%s-%s-%s" % (version, time.strftime("%m%d-%H%M%S"), suite.name)
    os.makedirs(FAILED, exist_ok=True)
    kept = os.path.join(FAILED, stem + ".log")

    try:
        shutil.copyfile(suite.log, kept)
    except OSError:
        return None

    serial = os.path.join(LOGS, "serial")

    for name in sorted(os.listdir(serial)) if os.path.isdir(serial) else []:
        if suite_serial(suite.name, name):
            try:
                shutil.copyfile(os.path.join(serial, name),
                                os.path.join(FAILED, stem + "-serial-" + name))
            except OSError:
                pass

    return kept


def what_failed(lines, after=4):
    """Each line that says a check failed, with the few after it that say
    why - wherever in the log it is, not only in its last lines."""
    picked = []

    for i, line in enumerate(lines):
        if line.startswith("not ok") or "FAIL:" in line:
            for j in range(i, min(len(lines), i + 1 + after)):
                if not picked or picked[-1] < j:
                    picked.append(j)

    return picked


def summary_of(suite):
    """The suite's own last PASS or FAIL line, which says what it checked."""
    try:
        with open(suite.log, errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return ""

    said = [l for l in lines if l.startswith(("PASS", "FAIL", "SKIP"))]
    return said[-1][:150] if said else ""


def uncovered_x86_parts():
    """`run_x86.py`'s parts that no suite here names.

    **The suites name their parts by hand**, so a part added to `run_x86.py`
    runs only when somebody asks for it by name. `power_button` was that part
    on 19 September, found by reading this file rather than by anything
    failing - and a test that never runs passes for ever. So the parts are
    held to `run_x86.PARTS`, read from the file itself.
    """
    import importlib.util

    spec = importlib.util.spec_from_file_location(
        "run_x86", os.path.join(ROOT, "tools", "run_x86.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    named = set()

    for suite in SUITES:
        if "tools/run_x86.py" in suite.cmd and "--parts" in suite.cmd:
            at = suite.cmd.index("--parts") + 1
            named.update(p for p in suite.cmd[at].split(",") if p)

    return [p for p in module.PARTS if p not in named]


def uncovered_display_phases():
    """The display harness's phases that no part here names.

    **The same trap as `uncovered_x86_parts`, one harness over.** Each part
    runs the phases it lists and a phase in no list is skipped without a
    word - it counts nothing and runs nothing. The scale's phase was that on
    22 September: written, wired into the harness, and reported as "0 on
    everything at 150 per cent" by a gate that passed. So the phases are
    read from `run_screenshot.py`, every `phase("<name>", ...)`, and each
    has to be in a part - the board's own, `@@BOARD@@`, standing for both.
    """
    import re

    with open(os.path.join(ROOT, "tools", "run_screenshot.py")) as f:
        called = re.findall(r'phase\("([^"]+)"', f.read())

    named = set(ph for part in DISPLAY_PARTS for ph in part)
    for phases in BOARD_OWN.values():
        named.update(phases)

    return [ph for ph in called if ph not in named]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 4,
                        help="compiles at once, for the images")
    # **Seven, measured** (`testing.md` 18.292): 70 suites took 601 s six at
    # a time and 520 s seven at a time on 30 September, with the suites' own
    # seconds the same - 3,301 and 3,310 - so the seventh slot was a core
    # sitting idle, not one more guest fighting for the others. This Mac has
    # ten: four fast, six efficient. `roadmap.md` 6zp had asked since 28
    # September; the answer came when the gate stood at 10:01.
    #
    # **Eight, measured again** (`testing.md` 18.396): on 4 October the gate
    # stood at 10:51 at seven, and ran in 9:44 at eight with the suites' own
    # seconds the same but for one that had grown - 4,229 and 4,290, the
    # difference Kosmos Write's suite gaining five phases that day. The
    # eighth slot was capacity, not contention.
    #
    # **Nine, measured a third time** (`testing.md` 18.419): on 6 October the
    # gate stood at 10:07 twice at eight, the share suites having joined it,
    # and ran in 9:13 at nine with the suites' own seconds within one per
    # cent - 4,471 and 4,518. Capacity again, not contention.
    #
    # **Ten, measured a fourth time** (`testing.md` 18.752): on 9 November
    # the gate stood at 10:55 and 11:11 at nine, 111 suites, and ran in
    # 9:56 at ten with the suites' own seconds 1.3 per cent apart - 5,536
    # and 5,610. This Mac has ten cores, so this is the last slot there is:
    # the next minute has to come out of the suites themselves.
    #
    # **Twelve, and that sentence was wrong** (`testing.md` 18.911): a slot
    # is not a core. A suite is a guest waiting on itself under TCG far more
    # than it is computing - `x86-dock`, the longest, used 115 s of
    # processor in 340 alone, a third of a core - so ten at once left the
    # Mac at about seven cores busy. On 19 November, every suite run each
    # time: 761 s at ten (6,319 suite-seconds), 588 s at twelve (6,617, 4.7%
    # more, a mean of 6.9 cores busy) and 564 s at fourteen (6,905, 9% more,
    # 7.6 busy and a median of 8.9 - contention beginning). Twelve takes
    # most of the gain while the suites' own seconds stay within a few per
    # cent; fourteen is where they start to pay for it. The failures seen
    # at both were known ones of load, each now fixed or on the roadmap.
    parser.add_argument("--at-once", type=int, default=12,
                        help="suites at once, before the quiet ones")
    parser.add_argument("--arm", action="store_true",
                        help="run the AArch64 suites too (held back for now)")
    parser.add_argument("--only", default="",
                        help="suites to run, by name, separated by commas")
    parser.add_argument("--plan", action="store_true",
                        help="say which suites would run, and why, and run none")
    parser.add_argument("--all", "--libs", dest="all", action="store_true",
                        help="run every suite, even one nothing it stands on changed for")
    args = parser.parse_args()

    # A path a library's suite watches that is not there watches nothing.
    gone = sorted(set(p for s in SUITES for p in (s.watch or [])
                      if not os.path.exists(os.path.join(ROOT, p))))

    if gone:
        print("FAIL: a library's suite watches what is not there: %s - "
              "correct its watch in tools/gate.py" % ", ".join(gone), flush=True)
        return 1

    unrun = uncovered_display_phases()

    if unrun:
        print("FAIL: run_screenshot.py has phases no display part runs: %s - "
              "name each in one of DISPLAY_PARTS in tools/gate.py"
              % ", ".join(unrun), flush=True)
        return 1

    missing = uncovered_x86_parts()

    if missing:
        print("FAIL: run_x86.py has parts no suite runs: %s - name each in "
              "one of the x86 suites in tools/gate.py" % ", ".join(missing),
              flush=True)
        return 1

    os.makedirs(LOGS, exist_ok=True)

    # The last run's serial lines go: a gate's are its own.
    shutil.rmtree(os.path.join(LOGS, "serial"), ignore_errors=True)
    started = time.monotonic()
    # What is in the temporary directory before any suite runs, so that what
    # is there after is what this run left (`scratch.py`).
    before = scratch.leftovers()
    have_x86 = shutil.which("x86_64-elf-gcc") is not None

    chosen = [s for s in SUITES if not args.only
              or s.name in args.only.split(",")]

    #
    # **Both processors** (`release1.md` R1-33). An ordinary run takes a
    # short set of ARM's suites, so that it stays short; `--arm`, `--all`
    # and a name in `--only` take the rest.
    #
    if not (args.arm or args.all or args.only):
        def later(s):
            return s.name.startswith("arm-") and not (
                s.name.startswith("arm-sandbox") or s.name in ARM_ALWAYS)

        held = [s.name for s in chosen if later(s)]
        chosen = [s for s in chosen if not later(s)]

        if held:
            print("SKIP: %d more AArch64 suites; ARM=1 and ALL=1 run them."
                  % len(held), flush=True)

    if not have_x86:
        print("SKIP: every x86-64 suite, because x86_64-elf-gcc is not "
              "installed.", flush=True)
        chosen = [s for s in chosen if not s.x86]

    # **A suite, only when what it stands on changed** (`RUNTIME` and
    # `WRITING` above): the same fingerprint as at its last pass, and it is
    # not run. `libraries.json` was the libraries' alone, and is read once.
    marks_file = os.path.join(LOGS, "passed.json")
    marks = {}

    for name in ("libraries.json", "passed.json"):
        try:
            with open(os.path.join(LOGS, name)) as f:
                marks.update(json.load(f))
        except (OSError, ValueError):
            pass

    system = system_print(SUITES)
    subject, untested = subject_prints(SUITES, system)
    prints = {s.name: fingerprint(s.watch) if s.watch else subject.get(s.name, system)
              for s in chosen}
    at_file = os.path.join(LOGS, "passed_at.json")

    try:
        with open(at_file) as f:
            passed_at = json.load(f)
    except (OSError, ValueError):
        passed_at = {}

    head = subprocess.run(["git", "-C", ROOT, "rev-parse", "HEAD"],
                          capture_output=True).stdout.decode().strip()

    if not args.all and not args.only:
        same = [s.name for s in chosen if marks.get(s.name) == prints[s.name]]
        chosen = [s for s in chosen if s.name not in same]

        if same:
            print("SKIP: %d suites, nothing they stand on changed since each passed%s; "
                  "ALL=1 runs them." % (len(same), ": " + ", ".join(same) if len(same) < 20 else ""),
                  flush=True)

        # **Why each runs** (T4): the changed files that reached it, named
        # once with the suites they brought - a selection that is wrong is
        # then a line to read rather than a gate to wonder about.
        mine = subject_files(SUITES)
        claimed = set().union(*mine.values())
        reasons = {}

        loose = set(untested)
        writing = tuple(WRITING) + tuple(owned(SUITES))
        docs = set(image_docs())

        for s in chosen:
            files = {p for p in changed_since(passed_at.get(s.name))
                     if not p.startswith(writing) or p in docs}
            if s.watch:
                files = {p for p in files if p.startswith(tuple(s.watch))}
            elif s.name in mine:
                files = {p for p in files if p in mine[s.name]
                         or (p not in claimed and p not in loose)}
                if "Makefile" in files and same_build_since(passed_at.get(s.name)):
                    files.remove("Makefile")
            key = ", ".join(sorted(files)[:3]) + (" and %d more" % (len(files) - 3)
                                                  if len(files) > 3 else "")
            reasons.setdefault(key or "(never passed here, or ALL)", []).append(s.name)

        for key, names in sorted(reasons.items(), key=lambda kv: -len(kv[1])):
            print("RUN: %d for %s: %s" % (len(names), key,
                                          " ".join(names) if len(names) <= 12
                                          else " ".join(names[:12]) + " ..."), flush=True)

        touched = sorted(set(untested) & changed_since(None))
        if touched:
            print("NOTE: no suite tests %s - the smoke tier alone runs for it"
                  % ", ".join(touched), flush=True)

        if args.plan:
            print("PLAN: %d suites would run" % len(chosen))
            return 0

        if not chosen:
            print("PASS: nothing to run - no suite stands on what changed since it last passed")
            return 0

    # 1. The images, before any suite starts.
    images = os.path.join(LOGS, "images.log")

    with open(images, "wb") as out:
        # ARM's applications, only if a suite chosen reads them (the
        # Makefile's `GATE_ARM_APPS`).
        arm_apps = any("build/user-test/apps" in " ".join(s.cmd) for s in chosen)
        bench = any(BENCH in s.cmd for s in chosen)
        built = subprocess.run(["make", "--no-print-directory",
                                "J=%d" % args.jobs, "GATE_ARM_APPS=%d" % arm_apps,
                                "GATE_BENCH=%d" % bench,
                                "gate-images"],
                               cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)

    print("%6.0fs  %s  %-16s" % (time.monotonic() - started,
                                 "PASS" if built.returncode == 0 else "FAIL",
                                 "images"), flush=True)

    if built.returncode != 0:
        with open(images, errors="replace") as f:
            print("".join(f.readlines()[-40:]))
        print("FAIL: the images did not build - %s has all of it" % images)
        return 1

    # 2. Everything that shares the machine happily, side by side.
    lock = threading.Lock()
    shared = [s for s in chosen if not s.alone]
    quiet = [s for s in chosen if s.alone]
    # **The longest first**, by what each took last time - kept in
    # `times.json` - so the last suite to finish is not a long one that
    # started late. A suite never timed goes first.
    times_file = os.path.join(LOGS, "times.json")

    try:
        with open(times_file) as f:
            last = json.load(f)
    except (OSError, ValueError):
        last = {}

    SUITE_TIMES.update(last)
    waiting = sorted(shared, key=lambda s: -last.get(s.name, 1e9))
    running = []

    while waiting or running:
        running = [t for t in running if t.is_alive()]

        while waiting and len(running) < args.at_once:
            t = threading.Thread(target=run,
                                 args=(waiting.pop(0), lock, started))
            t.start()
            running.append(t)

        time.sleep(0.2)

    # 3. And the ones that measure time, one at a time on a quiet machine.
    for suite in quiet:
        run(suite, lock, started)

    # 4. **And a suite that said it was starved, once more alone** (`testing.md`
    # 18.1021): one whose machine played too slowly to keep time under the
    # others' load, and said so with its evidence - never one that merely
    # failed. Its first failure is kept and printed; the second run decides.
    for suite in [s for s in shared if s.code != 0 and said_starved(s)]:
        with lock:
            print("        %-16s said it was starved under the others' load; "
                  "again, alone" % suite.name, flush=True)
        run(suite, lock, started)

    total = time.monotonic() - started
    failed = [s for s in chosen if s.code != 0]
    # Only this checkout's: a lane in a copy of the tree shares the
    # temporary directory, and its suites are not this run's (`scratch.made_in`).
    left = sorted(n for n in scratch.leftovers() - before
                  if scratch.made_in(n) in (None, ROOT))

    # **Only a suite that passed says how long it takes.** One that failed
    # usually failed early - x86-display-4 at 32 of its 171 seconds - and
    # remembered as that, it was started last next time and ran on alone
    # after everything else had finished: 11:07 for a gate of 8:43
    # (`testing.md` 18.220).
    last.update({s.name: round(s.took, 1) for s in chosen
                 if s.took is not None and s.code == 0})

    with open(times_file, "w") as f:
        json.dump(last, f, indent=1, sort_keys=True)

    # And each suite that passed, with what it stood on as it started.
    marks.update({s.name: prints[s.name] for s in chosen
                  if s.name in prints and s.code == 0})

    with open(marks_file, "w") as f:
        json.dump(marks, f, indent=1, sort_keys=True)

    passed_at.update({s.name: head for s in chosen if s.code == 0 and head})

    with open(at_file, "w") as f:
        json.dump(passed_at, f, indent=1, sort_keys=True)

    print()
    print("slowest: " + ", ".join("%s %.0fs" % (s.name, s.took) for s in
                                  sorted(chosen, key=lambda s: -s.took)[:6]))
    # And what the gate spent: on ten cores a whole gate can end no sooner
    # than its processor over ten, however the suites are packed.
    timed = [s for s in chosen if s.cpu is not None]
    if timed:
        spent = sum(s.cpu for s in timed)
        print("processor: %.0f s in all, %.0f s over %d cores; the most: %s"
              % (spent, spent / (os.cpu_count() or 1), os.cpu_count() or 1,
                 ", ".join("%s %.0fs" % (s.name, s.cpu) for s in
                           sorted(timed, key=lambda s: -s.cpu)[:6])))
        cpu_file = os.path.join(LOGS, "cpu.json")
        try:
            with open(cpu_file) as f:
                kept = json.load(f)
        except (OSError, ValueError):
            kept = {}
        kept.update({s.name: round(s.cpu, 1) for s in timed if s.code == 0})
        with open(cpu_file, "w") as f:
            json.dump(kept, f, indent=1, sort_keys=True)

    for s in failed:
        print()
        print("--- %s, the end of %s" % (s.name, s.log))

        with open(s.log, errors="replace") as f:
            lines = f.read().splitlines()

        tail = max(0, len(lines) - 30)
        early = [i for i in what_failed(lines) if i < tail]

        # What failed and why, from above the tail, then the tail.
        if early:
            last = None

            for i in early:
                if last is not None and i != last + 1:
                    print("  ...")
                print(lines[i])
                last = i

            print("  ... the last lines:")

        print("\n".join(lines[tail:]).rstrip())

        if getattr(s, "kept", None):
            print("(kept as %s)" % os.path.relpath(s.kept, ROOT))

    print()

    #
    # **A run leaves nothing in the temporary directory.** Nineteen gigabytes
    # of it filled this Mac's disk on 19 September, a few hundred megabytes a
    # run, and the first sign was a suite dying of a full disk in a place
    # that had nothing to do with it. Checked here, after every suite, rather
    # than trusted to each: a tool that makes a temporary file any way but
    # `scratch.py` is refused by `test_scratch.py`, and one that is killed
    # before it can tidy up is named here, by what made it.
    #
    for name in left:
        print("LEFT BEHIND: %s, by %s"
              % (name, scratch.made_by(name) or "nothing that says"))

    if left:
        print()

    if failed or left:
        print("FAIL: %d of %d suites in %.0f s - %s%s"
              % (len(failed), len(chosen), total,
                 ", ".join(s.name for s in failed) or "every suite passed",
                 ("; and %d left in the temporary directory" % len(left))
                 if left else ""))
        return 1

    print("PASS: %d suites in %.0f s (%d:%02d)" % (len(chosen), total,
                                                   total // 60, total % 60))

    for s in chosen:
        line = summary_of(s)

        if line:
            print("  %-16s %s" % (s.name, line))

    return 0


if __name__ == "__main__":
    sys.exit(main())
