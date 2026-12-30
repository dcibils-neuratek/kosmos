#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What a person is told when a driver keeps failing (`docs/restart.md`, step
6, H3): one message with Try Again, which starts the driver, and another when
it fails again. A driver that cannot be started again is told of without the
button, and one stopped on purpose is not told of at all.

Usage: run_setaside.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
WIDTH, HEIGHT = 1920, 1200
# The desktop's own card is the kernel's; this one's driver hangs a second
# after every start.
CARD = ("-netdev", "user,id=n1", "-device", "e1000e,netdev=n1",
        "-fw_cfg", "name=opt/kosmos/e1000fault,string=hangs",
        "-fw_cfg", "name=opt/kosmos/fb,string=%dx%d" % (WIDTH, HEIGHT))


def main():
    fails, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(complaint)

    telnet = scratch.port()
    guest = S.boot(IMAGE, telnet, scratch.port(), extra=CARD)

    def click(x, y):
        guest.mouse_to(*R._to_tablet(x, y, WIDTH, HEIGHT))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        guest.wait_for("setaside: told that e1000 is left off", "the driver left off and said", 0)
        check(guest.seen.count("setaside: told that") == 1, "told of more than the one driver")
        check(guest.seen.count("the Intel Ethernet driver started again") == 3,
              "the driver was not started three times first")

        guest.wait_for(" button Try Again at ", "the message's button on the screen", 0)
        time.sleep(1)
        x, y, w, h = (int(v) for v in re.findall(r" button Try Again at (\d+),(\d+) (\d+)x(\d+)",
                                                 guest.seen)[-1])
        time.sleep(1)

        if os.environ.get("KOSMOS_KEEP"):
            with open(os.environ["KOSMOS_KEEP"], "wb") as out:
                out.write(guest.screendump())

        mark = len(guest.seen)
        click(x + w // 2, y + h // 2)
        guest.wait_for("setaside: e1000: started again", "Try Again starting the driver", since=mark)
        check("init: the Intel Ethernet driver started" in guest.seen[mark:], "init did not start it")
        guest.wait_for("setaside: told that e1000 is left off", "told again when it failed again", since=mark)

        session = S.connect(telnet)
        said = session.run("service").decode("utf-8", "replace")
        check(re.search(r"e1000 +gave up", said) is not None, "`service` does not say it gave up: " + said[:300])

        mark = len(guest.seen)
        session.run("service stop wgd")
        time.sleep(8)
        check("setaside: told" not in guest.seen[mark:], "one stopped on purpose was told of")

        mark = len(guest.seen)
        session.run("kill backlight")
        guest.wait_for("setaside: told that backlight is left off", "the backlight's end said", since=mark)
        said = session.run("setaside backlight").decode("utf-8", "replace")
        check("it is not left off" in said, "a driver that cannot start again was started: " + said)
        said = session.run("setaside wgd").decode("utf-8", "replace")
        check("it is not left off" in said, "one stopped on purpose was started: " + said)
    except Exception as why:                    # noqa: BLE001 - said below
        fails.append("%s\n%s" % (str(why)[:400], guest.seen[-900:]))
    finally:
        guest.close()

    if fails:
        print("FAIL: a driver left off:\n  " + "\n  ".join(fails))
        return 1

    print("PASS: %d checks on a driver left off - told once with Try Again, started by it, told again when it "
          "failed again; one that cannot start again said without the button; one stopped on purpose not said"
          % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
