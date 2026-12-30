#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A driver that hangs is ended and started again (`docs/restart.md`, step 6).

Four machines with an Intel e1000e, side by side:

- `once`: the driver stops answering thirty seconds after boot. init must say
  it has not answered, end it and start it again, and a ping to QEMU's router
  must be answered afterwards. Nothing else may be ended meanwhile.
- `stopped`: `service stop e1000`. The card's bus mastering must be off, read
  from its configuration space through QEMU's monitor, and on again after
  `service start e1000`, with a ping answered.
- `always`: a driver that hangs every time must be left off after four.
- `starved`: one processor, and a program above the servers that computes for
  forty seconds. Servers with no time to answer must be left alone.

Control, run by hand: `hal_device_let_go` made to return at once. `stopped`
must then fail on the card's command register.

Usage: run_watchdog.py [X86_IMAGE]
"""

import os
import re
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
SLOT = 0x10
CARD = ["-netdev", "user,id=n0", "-device", "e1000e,netdev=n0,addr=0x%x" % SLOT]
DRIVER = "the Intel Ethernet driver"


def machine(fault=None, cpus=None):
    kept = R.X86_ARGS
    R.X86_ARGS = kept + CARD + (["-fw_cfg", "name=opt/kosmos/e1000fault,string=" + fault]
                                if fault else []) + (["-smp", str(cpus)] if cpus else [])
    try:
        return R.Guest(IMAGE, 180)
    finally:
        R.X86_ARGS = kept


def ask(guest, line):
    """What QEMU's monitor answers to one line."""
    guest._connect_monitor()
    guest._drain_monitor()
    guest.monitor.sendall((line + "\n").encode())
    time.sleep(0.2)
    return guest.monitor.recv(65536).decode("utf-8", "replace")


def command_register(guest):
    """The card's PCI command register, through the two ports a PC reads it by.
    The guest uses them too, so the address is read back, and a value read
    while the guest had put another there is not counted."""
    where = 0x80000000 | SLOT << 11 | 4

    def value(line):
        said = ask(guest, line)
        found = re.search(r"= *(0x[0-9a-fA-F]+)", said)
        if not found:
            raise RuntimeError("QEMU's monitor did not read the card: %r" % said[-200:])
        return int(found.group(1), 16)

    for _ in range(20):
        ask(guest, "stop")
        ask(guest, "o /w 0xcf8 0x%x" % where)
        got = value("i /w 0xcfc")
        still = value("i /w 0xcf8")
        ask(guest, "cont")
        if still == where:
            return got & 0xFFFF
        time.sleep(0.2)
    raise RuntimeError("the guest kept reading other devices")


def ping(guest, when):
    """The first ping may go out before the stack has attached again."""
    for _ in range(10):
        mark = len(guest.seen)
        guest.type("ping 10.0.2.2")
        guest.wait_for(R.PROMPT, "answered ping " + when, since=mark + 1)
        if re.search(r"\b[1-9]\d* (received|answered|of \d+ came back)|time[= ]|\d ms", guest.seen[mark:]):
            return True
        time.sleep(1)
    return False


def once(fails):
    guest = machine("hang")
    try:
        guest.wait_for(R.PROMPT, "reached the shell prompt")
        guest.wait_for("init: %s has not answered for" % DRIVER, "noticed the driver hanging")
        guest.wait_for("may not reach memory: its driver ended", "cut the card off from memory")
        guest.wait_for("init: %s started again (1 of 3" % DRIVER, "started the driver again")
        if not ping(guest, "after the hang"):
            fails.append("once: no ping came back after the driver was started again: "
                         + guest.seen[-300:])
        time.sleep(20)
        ended = re.findall(r"init: (.*) has not answered", guest.seen)
        if ended != [DRIVER]:
            fails.append("once: ended for silence: %r" % ended)
    finally:
        guest.close()


def stopped(fails):
    guest = machine()
    try:
        guest.wait_for(R.PROMPT, "reached the shell prompt")
        if not ping(guest, "at first"):
            fails.append("stopped: no ping came back at first: " + guest.seen[-300:])
        if not command_register(guest) & 4:
            fails.append("stopped: bus mastering is off while the driver runs")
        for turn in (1, 2):
            mark = len(guest.seen)
            guest.type("service stop e1000")
            guest.wait_for("service: e1000 stopped", "stopped the driver", since=mark)
            guest.wait_for("may not reach memory", "said the card is cut off", since=mark)
            if command_register(guest) & 4:
                fails.append("stopped: bus mastering is on with no driver, time %d" % turn)
            mark = len(guest.seen)
            guest.type("service start e1000")
            guest.wait_for("service: e1000 started", "started the driver", since=mark)
            if not ping(guest, "after start %d" % turn):
                fails.append("stopped: no ping came back after start %d: %s" % (turn, guest.seen[-300:]))
            if not command_register(guest) & 4:
                fails.append("stopped: bus mastering is off after start %d" % turn)
    finally:
        guest.close()


def always(fails):
    guest = machine("hangs")
    try:
        guest.wait_for(R.PROMPT, "reached the shell prompt")
        guest.wait_for("init: %s died 4 times in five minutes; not started again" % DRIVER,
                       "left the driver off")
        mark = len(guest.seen)
        guest.type("hello")
        guest.wait_for("Hello from a process", "still ran a program", since=mark)
        if guest.seen.count("%s started again" % DRIVER) != 3:
            fails.append("always: started again %d times, not 3"
                         % guest.seen.count("%s started again" % DRIVER))
    finally:
        guest.close()


def starved(fails):
    guest = machine(cpus=1)
    try:
        guest.wait_for(R.PROMPT, "the prompt")
        time.sleep(6)
        guest.type('local t = sys.ticks() + 40 * sys.info().counter_hz '
                   'while sys.ticks() < t do end print("comp" .. "uted")\n')
        guest.wait_for_line("computed", "the program finishing")
        ended = [l for l in guest.seen.splitlines() if "has not answered for" in l]
        if ended:
            fails.append("starved: " + "; ".join(ended))
    finally:
        guest.close()


def norandom(fails):
    """With no random numbers the stack's private doors are shut: the firewall
    is told so, still answers, and is not taken for one that hangs."""
    kept = R.X86_ARGS
    at = kept.index("virtio-rng-pci")
    R.X86_ARGS = kept[:at - 1] + kept[at + 1:]
    try:
        guest = machine()
    finally:
        R.X86_ARGS = kept
    try:
        guest.wait_for(R.PROMPT, "reached the shell prompt")
        guest.wait_for("net: no random numbers for a door", "said its doors are shut")
        time.sleep(20)                          # longer than the watchdog allows
        mark = len(guest.seen)
        guest.type("fw")
        guest.wait_for("firewall: on", "the firewall answered", since=mark)
        ended = [l for l in guest.seen.splitlines() if "has not answered for" in l]
        if ended:
            fails.append("norandom: " + "; ".join(ended))
    finally:
        guest.close()


def main():
    fails = []

    def run(case):
        try:
            case(fails)
        except Exception as e:                  # noqa: BLE001 - said below
            fails.append("%s: %s" % (case.__name__, str(e)[:600]))

    threads = [threading.Thread(target=run, args=(c,)) for c in ((once, stopped, always, starved, norandom) if len(sys.argv) < 3 else (globals()[sys.argv[2]],))]
    for t in threads:
        t.start()
        time.sleep(0.5)                         # the arguments are one list, read at start
    for t in threads:
        t.join()

    if fails:
        print("FAIL: a driver that hangs:\n  " + "\n  ".join(fails))
        return 1

    print("PASS: a driver that hangs - ended and started again with the network back and nothing "
          "else touched; its card cut off from memory while no driver runs; left off after "
          "the fourth time; servers with no time to answer left alone; and a firewall that "
          "answers on a machine with no random numbers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
