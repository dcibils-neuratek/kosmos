#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Binder in a sandbox's Linux: Android's A1 (`docs/android.md`).

Waydroid needs one thing of the guest's kernel that Alpine's `virt` kernel
leaves out: binder, and binderfs to make its devices. Alpine's `lts` kernel,
from the same netboot release, has both built in (`tools/alpine.py --kernel
lts`). The ARM machine is started at EL2 with two images on its `/Home` -
`alpine`, the `virt` kernel every sandbox suite boots, and `android`, the
`lts` one - and a small script in a folder shared into each. Held to:

  * **binder, with `lts`**: `binder` in `/proc/filesystems`, binderfs
    mounted at `/dev/binderfs`, and the three devices Android asks for -
    `binder`, `hwbinder`, `vndbinder` - there with `binder-control`;
  * **its devices found, with `virtio_mmio` a module**: `lts` builds the
    transport as a module, loaded from the initramfs, and finds the
    devices in the device tree the monitor writes - shown by the folder's
    file read through virtio-fs, which stands on it;
  * **the control, `virt`**: the same script, the same folder read - and
    no binder, so binderfs will not mount. The difference is the kernel.

Neither kernel's modloop is on the disk: nothing here mounts one.

Usage: run_android_binder.py <image>
"""

import os
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_screenshot as R                                   # noqa: E402
import scratch                                               # noqa: E402
from run_sandbox import guest_line                           # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))

# What each kernel is asked: a line a fact, each said whether or not it holds.
CHECK = """echo "kernel $(uname -r)"
if grep -qw binder /proc/filesystems; then echo "binderfs: in the kernel"; else echo "binderfs: absent"; fi
mkdir -p /dev/binderfs
if mount -t binder binder /dev/binderfs 2>/dev/null; then
    echo "binderfs: mounted"
    echo "binder nodes: $(ls /dev/binderfs | sort | tr '\\n' ' ')"
else
    echo "binderfs: would not mount"
fi
if grep -q '^virtio_mmio ' /proc/modules; then echo "virtio_mmio: a module, loaded"; else echo "virtio_mmio: not a loaded module"; fi
echo "share: $(cat /work/hello.txt)"
"""


def main():
    image = sys.argv[1]
    folder = scratch.path("android-binder-home")
    disk = scratch.path("android-binder-home.img")
    images = os.path.join(folder, "Sandboxes", "Images")

    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(os.path.join(folder, "Projects", "android"))

    with open(os.path.join(folder, "Projects", "android", "binder.sh"), "w") as f:
        f.write(CHECK)

    with open(os.path.join(folder, "Projects", "android", "hello.txt"), "w") as f:
        f.write("read through virtio-fs\n")

    steps = []

    for name, kernel in (("alpine", "virt"), ("android", "lts")):
        os.makedirs(os.path.join(images, name))

        with open(os.path.join(images, name, "package.txt"), "w") as f:
            f.write("name        %s\ntitle       Alpine Linux, %s\nkind        sandbox\n" % (name, kernel))

        steps.append([sys.executable, os.path.join(HERE, "alpine.py"), "--kernel", kernel,
                      "--no-modloop", os.path.join(images, name)])

    steps.append([sys.executable, os.path.join(HERE, "homeimage.py"), folder, disk, "256"])

    for step in steps:
        made = subprocess.run(step, capture_output=True, text=True)

        if made.returncode != 0:
            print("FAIL: %s would not run:\n%s%s" % (os.path.basename(step[1]), made.stdout, made.stderr))
            return 1

    R.virtualize("1G")
    R.extra_args(image, ["-drive", "file=%s,format=raw,if=none,id=home" % disk,
                         "-device", R.device(image, "blk") + ",drive=home"])
    guest = R.Guest(image, 120)
    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def until(text, since, seconds):
        end = time.monotonic() + seconds
        while (text not in guest.seen[since:].replace("\r", "")
               and time.monotonic() < end):
            time.sleep(0.3)
            guest._read_available()
        return guest.seen[since:].replace("\r", "")

    def run(name):
        # 512 MB: `lts`'s Image alone is 40 MB, and it is a kernel for
        # machines rather than for small guests.
        at = len(guest.seen)
        guest.type(guest_line("sandbox run %s --memory 512 --share /Home/Projects/android:/work:ro "
                              "-- sh /work/binder.sh" % name))
        return until("the sandbox is gone", at, 300)

    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        said = run("android")
        check("\nkernel 6.18.52-0-lts\n" in said,
              "the android image did not boot Alpine's lts kernel: %r" % said[-800:])
        check("\nbinderfs: in the kernel\n" in said and "\nbinderfs: mounted\n" in said,
              "lts did not have binder, or binderfs would not mount: %r" % said[-800:])
        nodes = re.search(r"\nbinder nodes: ([^\n]*)\n", said)
        named = set(nodes.group(1).split()) if nodes else set()
        check({"binder", "hwbinder", "vndbinder", "binder-control"} <= named,
              "binderfs did not make binder, hwbinder and vndbinder: %r" % (nodes.group(0) if nodes else said[-500:]))
        check("\nvirtio_mmio: a module, loaded\n" in said,
              "lts's virtio_mmio was not loaded as a module: %r" % said[-500:])
        check("\nshare: read through virtio-fs\n" in said,
              "lts did not find its devices - the shared folder was not read: %r" % said[-500:])
        check(re.search(r"sandbox: sh exited 0 after", said) is not None,
              "the check did not end cleanly under lts: %r" % said[-400:])

        # The control: the kernel every sandbox has booted, without binder.
        said = run("alpine")
        check("\nkernel 6.18.52-0-virt\n" in said,
              "the alpine image did not boot Alpine's virt kernel: %r" % said[-800:])
        check("\nbinderfs: absent\n" in said and "\nbinderfs: would not mount\n" in said,
              "virt, the control, had binder - the check proves nothing: %r" % said[-800:])
        check("\nshare: read through virtio-fs\n" in said,
              "the control did not read the shared folder, so it proves nothing: %r" % said[-500:])

        check("\x1b" not in guest.seen, "a terminal escape reached Kosmos's console")
    finally:
        transcript = guest.seen
        guest.close()

    if failed:
        print("FAIL: %d of %d checks on binder in a sandbox:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print("--- the guest said ---\n" + transcript[-4000:])
        return 1

    print("PASS: %d checks on binder in a sandbox (Alpine's lts kernel at EL2 under Kosmos: "
          "binderfs mounted, binder, hwbinder and vndbinder made, its devices found with "
          "virtio_mmio a module; the virt kernel, the control, without binder)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
