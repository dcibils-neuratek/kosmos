#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Packages from a server whose index has to be signed (`docs/packages.md` P7).

A server on this Mac offers one package, its index signed with a test key
the boot names, and sends the index from another address as GitHub does.
The guest is held to:

  * installing from the signed index, through the redirect;
  * refusing an index changed after it was signed;
  * refusing one with no signature, and one signed by another key;
  * refusing a zip that is whole and is not the one the index names, with
    the installed one left as it was;
  * saying so in the Packages window;
  * the released packages' address, made from the protocols.

Usage: run_packagessigned.py <image>
"""

import hashlib
import http.server
import os
import re
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_install as I                                      # noqa: E402 - its disk first
import run_screenshot as R                                   # noqa: E402
import scratch                                               # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIGNFILE = os.path.join(ROOT, "build", "host", "signfile")


def main():
    image = sys.argv[1]
    folder = scratch.directory("packagessigned")
    served = {}

    subprocess.run(["make", "--no-print-directory", "build/host/signfile"], cwd=ROOT, check=True,
                   stdout=subprocess.DEVNULL)

    def key(name, digit):
        path = os.path.join(folder, name)
        with open(path, "w") as f:
            f.write(digit * 64 + "\n")
        return path

    ours, other = key("ours", "1"), key("other", "2")

    def signfile(*args):
        return subprocess.run([SIGNFILE, *args], check=True, capture_output=True).stdout

    def offer(version, text, signer=ours):
        """Offers hello at `version`, its index signed by `signer`."""
        zipped, f = I.package("Hello", {"hello.txt": text},
                              dict(I.facts("hello", "Hello", "/Home/Apps/Hello"), version=version))
        index = ("\n" + I.P.facts_text(f) + "zip         %d\nsha256      %s\n"
                 % (len(zipped), hashlib.sha256(zipped).hexdigest())).encode()
        path = os.path.join(folder, "index")
        with open(path, "wb") as out:
            out.write(index)
        served.update({"/moved/index.txt": index, "/index.sig": signfile("sign", signer, path),
                       "/hello.zip": zipped})

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/index.txt":
                self.send_response(302)
                self.send_header("Location", "http://%s/moved/index.txt" % self.headers["Host"])
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            body = served.get(self.path)
            if body is None:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    httpd = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Handler)
    port = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    R.extra_args(image, ["-netdev", "user,id=net0",
                         "-device", R.device(image, "net") + ",netdev=net0",
                         "-fw_cfg", "name=opt/kosmos/packages,string=http://10.0.2.2:%d/" % port,
                         "-fw_cfg", "name=opt/kosmos/packages-key,string="
                         + signfile("public", ours).decode().strip()])
    guest = R.Guest(image, 120)
    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def run(command, until, seconds=60):
        mark = len(guest.seen)
        guest.type(command)
        deadline = time.monotonic() + seconds
        while until not in guest.seen[mark:] and time.monotonic() < deadline:
            time.sleep(0.2)
            guest._read_available()
        time.sleep(0.5)
        guest._read_available()
        return guest.seen[mark:].replace("\r", "")

    def installed():
        said = run('print("HAS" .. "=" .. tostring(fs.read("/Home/Apps/Hello/hello.txt")))', "HAS=", 20)
        m = re.search(r"HAS=(\w+)", said)
        return m and m.group(1)

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        run('for _ = 1, 100 do local i = fs.net_info("/Network") '
            'if i and i.address and i.address ~= "\\0\\0\\0\\0" then break end sys.sleep(25) end '
            'print("NET" .. "-UP")', "NET-UP", 60)

        offer("1.0", "first")
        said = run("pkg install hello", "pkg: hello - ")
        check(installed() == "first", "a signed index did not install its package:\n" + said[-600:])

        # The list changed after it was signed.
        offer("2.0", "second")
        served["/moved/index.txt"] = served["/moved/index.txt"].replace(b"a test's", b"changed!")
        said = run("pkg install hello", "not signed")
        check("not signed by Kosmos" in said and installed() == "first",
              "an index changed after it was signed was used:\n" + said[-600:])

        del served["/index.sig"]
        said = run("pkg install hello", "not signed")
        check("not signed by Kosmos" in said and installed() == "first",
              "an index with no signature was used:\n" + said[-600:])

        offer("2.0", "second", other)
        said = run("pkg install hello", "not signed")
        check("not signed by Kosmos" in said and installed() == "first",
              "an index signed by another key was used:\n" + said[-600:])

        # Another package's zip, whole and with a manifest of its own, under
        # the name the list gives.
        offer("2.0", "second")
        swapped, _ = I.package("Hello", {"hello.txt": "stolen"},
                               dict(I.facts("hello", "Hello", "/Home/Apps/Hello"), version="2.0"))
        true_zip, served["/hello.zip"] = served["/hello.zip"], swapped
        said = run("pkg install hello", "pkg: hello - ")
        check(installed() == "first", "a zip the index does not name was installed:\n" + said[-600:])

        served["/hello.zip"] = true_zip
        said = run("pkg install hello", "pkg: hello - ")
        check(installed() == "second", "the package itself did not install after the swapped one:\n" + said[-600:])

        said = run('local p = use("/Kosmos/Libraries/packages.lua") p.server = function() end '
                   'p.KEY = "" local none = p.source() p.KEY = "00" print("SOURCE" .. "=" .. '
                   'tostring(none) .. " " .. tostring(p.source()))', "SOURCE=", 20)
        check("SOURCE=nil https://github.com/dcibils-neuratek/kosmos/releases/download/packages-x86_64-"
              + I.STAMP in said, "the released packages' address is wrong:\n" + said[-400:])

        # The window, with a list that is not signed.
        offer("3.0", "third", other)
        run("wm packages:--tell", "not signed by Kosmos", 90)
        check("packages: the server did not answer: its list of packages is not signed by Kosmos"
              in guest.seen, "the Packages window did not refuse the unsigned list")
        time.sleep(1.5)
        with open(os.path.join("build", "gate", "x86-packages-signed.ppm"), "wb") as f:
            f.write(guest.screendump())
    finally:
        transcript = guest.seen
        guest.close()
        httpd.shutdown()

    if failed:
        print("FAIL: %d of %d checks on signed packages:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("PASS: %d checks on signed packages (installed from a signed list through a redirect; "
          "a changed list, one with no signature and one signed by another key refused; a swapped "
          "zip refused with the installed one kept; the window saying so)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
