#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""run-kosmos-x86.sh on machines this one is not.

`uname` and QEMU are stand-ins on PATH, and the QEMU writes its arguments
down, so each computer's accelerator, window and sound can be read.
"""

import os
import subprocess
import sys

import scratch

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "run-kosmos-x86.sh")

fails = []
checks = 0


def check(ok, what):
    global checks
    checks += 1
    if not ok:
        fails.append(what)


def tool(folder, name, body):
    path = os.path.join(folder, name)
    with open(path, "w") as f:
        f.write("#!/bin/sh\n" + body)
    os.chmod(path, 0o755)


def run(system, machine, *options, kvm=None, sound=(), drivers="none pa pipewire"):
    """The arguments QEMU is given there, and what the script says."""
    d = scratch.directory("runx86")

    with open(SCRIPT) as f, open(os.path.join(d, "run.sh"), "w") as g:
        g.write(f.read())
    for name in ("kosmos-0.0.9-x86_64.bin", "kosmos-0.0.10-x86_64.bin",
                 "kosmos-0.0.10-home.img"):
        open(os.path.join(d, name), "w").close()

    bin_ = os.path.join(d, "bin")
    os.mkdir(bin_)
    tool(bin_, "uname", 'case "$1" in -m) echo %s ;; *) echo %s ;; esac\n'
         % (machine, system))
    tool(bin_, "qemu-system-x86_64",
         'if [ "$1" = "-audiodev" ] && [ "$2" = "help" ]; then\n'
         "  printf '%%s\\n' %s; exit 0\nfi\n"
         "printf '%%s\\n' \"$@\"\n" % drivers)

    device = os.path.join(d, "kvm")
    if kvm is not None:
        open(device, "w").close()
        os.chmod(device, kvm)
    for name in sound:
        os.makedirs(os.path.dirname(os.path.join(d, name)), exist_ok=True)
        open(os.path.join(d, name), "w").close()

    env = dict(os.environ, PATH=bin_ + ":" + os.environ["PATH"],
               KOSMOS_KVM=device, XDG_RUNTIME_DIR=d)
    r = subprocess.run(["sh", os.path.join(d, "run.sh"), *options], env=env,
                       capture_output=True, text=True)
    check(r.returncode == 0, "%s %s %s ended %d: %s"
          % (system, machine, options, r.returncode, r.stderr))
    return " ".join(r.stdout.split("\n")), r.stderr


said, err = run("Linux", "x86_64", kvm=0o600, sound=["pipewire-0", "pulse/native"])
check("-accel kvm -accel tcg" in said, "Linux with KVM does not use it")
check("-display gtk" in said, "Linux does not open a GTK window")
check("-audiodev pipewire,id=a0" in said, "Linux with PipeWire does not play through it")
check("kosmos-0.0.10-x86_64.bin" in said.split("-kernel ")[1], "the newest kernel is not the one started")
check(err == "", "Linux with KVM complains: " + err)

said, err = run("Linux", "x86_64", kvm=0o600, sound=["pulse/native"])
check("-audiodev pa,id=a0" in said, "Linux with PulseAudio does not play through it")

said, _ = run("Linux", "x86_64", kvm=0o600, sound=["pipewire-0"], drivers="none alsa")
check("-audiodev none,id=a0" in said, "a QEMU without PipeWire is asked for it")

said, err = run("Linux", "x86_64", kvm=0o000)
check("-accel" not in said and "usermod" in err, "KVM nobody may use is not explained")

said, err = run("Linux", "x86_64")
check("-accel" not in said and "No KVM" in err, "a machine without KVM is not told so")
check("-audiodev none,id=a0" in said, "a machine without a sound server is given one")

said, err = run("Linux", "aarch64", kvm=0o600)
check("-accel" not in said, "an ARM Linux is told to run x86-64 on KVM")

said, _ = run("Linux", "x86_64", "-emulate", kvm=0o600)
check("-accel" not in said, "-emulate still accelerates")

said, _ = run("Darwin", "x86_64")
check("-accel hvf -accel tcg" in said and "-display cocoa" in said
      and "-audiodev coreaudio,id=a0" in said, "an Intel Mac is not run on its own processor")

said, _ = run("Darwin", "arm64")
check("-accel" not in said and "-display cocoa" in said, "an Apple-silicon Mac does not emulate")

said, _ = run("Linux", "x86_64", "-serial", kvm=0o600)
check("-nographic" in said and "-display" not in said and "-audiodev" not in said,
      "-serial opens a window or a sound card")

for f in fails:
    print("FAIL: " + f)
if fails:
    sys.exit(1)
print("PASS: %d checks on run-kosmos-x86.sh, on Linux and on both Macs." % checks)
