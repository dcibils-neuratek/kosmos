#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Android booted in a sandbox, no screen asked of it: Android's A2
(`docs/android.md`).

The ARM machine at EL2, 7 GB, with Android's sandbox image on its `/Home`
- Alpine's `lts` kernel built here, for binder and `process_vm_readv`
(`tools/linuxkernel.py`), and LineageOS 20's system and vendor
images held to the sums Waydroid publishes (`tools/android_suite.py`) - and
Alpine's packages served from this Mac. The Linux window opened on Android's
own disk, 3 GB of memory, with `cage` running `waydroid session start`:
Android starts in the background and draws nothing. Held to:

  * **set up**: the disk made, Alpine and Waydroid installed onto it
    through Kosmos's network, and Linux booted from it into `cage`;
  * **Waydroid initialised** from the Android package's images, SwiftShader set,
    and its container service listening on the guest's system bus;
  * **Android booted**: `sys.boot_completed` 1, asked in its container -
    which is binder, LXC and memfd working on Kosmos's devices;
  * **as decided**: `sys.use_memfd` true (no ashmem since Linux 5.18),
    `ro.hardware.gralloc` default, and SwiftShader drawing (D3) - under
    the image's own EGL, which is ANGLE over SwiftShader's Vulkan;
  * **its network**: Kosmos's gateway, 10.0.3.2, answering a ping from
    inside Android - through Waydroid's bridge and NAT, the guest's
    virtio-net and Kosmos's stack.

**Long, and outside the gate**: under TCG the first run installs about 130
packages and Android boots on one emulated core with nothing faster than
SwiftShader - expect between half an hour and an hour and a half, most of
it Android's first boot (`docs/android.md`, *Built*). The first run on a
Mac also fetches 1.06 GB of Android's images, kept in
`build/downloads/waydroid` after.

What it said, and Waydroid's accounts, are kept in `build/gate/` as
`arm-android-boot.*`.

Usage: run_android_boot.py <image>
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import android_suite as A                                     # noqa: E402

APP = "dbus-run-session waydroid session start"


def main():
    image = sys.argv[1]
    disk, repo = A.prepare("android-boot")
    httpd = A.serve(repo)
    guest = A.machine(image, disk)
    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    took = None

    try:
        at = A.open_android(guest, httpd.server_address[1], APP, "640x480")
        A.set_up(guest, at, check, APP)

        said = A.until(guest, r"kosmos-android: images: ([^\n]*)", at, 600)
        check(said is not None and said.group(1) == "/kosmos/android",
              "Waydroid was not pointed at the Android package's images: %r"
              % (said.group(0) if said else guest.seen[-1500:]))

        took = A.booted(guest, at, check, 7200)

        if took is not None:
            props = A.until(guest, r"kosmos-android: memfd (\S*), egl (\S*), gralloc ([^,\s]*)", at, 300)
            check(props is not None and props.group(1) == "true" and props.group(3) == "default",
                  "Android was not on memfd and the default gralloc: %r"
                  % (props.group(0) if props else None))
            gles = A.until(guest, r"kosmos-android: vulkan [^\n]*GLES: ([^\n]*)", at, 300)
            check(gles is not None and "SwiftShader" in gles.group(1),
                  "Android was not drawn by SwiftShader: %r" % (gles.group(0) if gles else None))
            net = A.until(guest, r"kosmos-android: network: ([^\n]*)", at, 300)
            check(net is not None and net.group(1) == "the gateway answered",
                  "Android's network did not reach Kosmos's gateway: %r" % (net.group(0) if net else None))

        check("android: serial: kosmos-session: ended" not in guest.seen[at:],
              "the session ended while Android was running: %r" % guest.seen[-1500:])
    finally:
        transcript = guest.seen
        guest.close()
        httpd.shutdown()

    A.keep(transcript, disk, "arm-android-boot")

    if failed:
        print("FAIL: %d of %d checks on Android booted in a sandbox:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        lines = [l for l in transcript.replace("\r", "").split("\n") if "kosmos-android:" in l]
        print("--- what Android's session said ---\n" + "\n".join(lines[-40:]))
        print("--- the guest said ---\n" + transcript[-4000:])
        return 1

    print("PASS: %d checks on Android booted in a sandbox (Waydroid on the lts kernel built here, at "
          "EL2 under Kosmos: set up from this Mac, LineageOS 20 booted in %s s by its own "
          "sys.boot_completed, on memfd and SwiftShader, its network reaching Kosmos's gateway)"
          % (checks, took))
    return 0


if __name__ == "__main__":
    sys.exit(main())
