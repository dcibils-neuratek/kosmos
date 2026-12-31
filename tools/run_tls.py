#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""HTTPS from Kosmos: `fetch https://` through the TLS Kit (BearSSL).

`roadmap.md`, the browser: TLS, steps 2 to 5 - Diego, 30 September: "Go for
it". A TLS server runs on this Mac, three of them, reached from the guest at
10.0.2.2 through QEMU's network, with a certificate authority made for the
test here and handed to the guest as `/Home/ca.der`:

  - a page fetched whole, the certificate named for `kosmos-test.local` and
    signed by that authority - the right answer;
  - refused, with the reason a person would want: the same server asked for
    another name; a certificate out of its dates; one signed by an authority
    the guest was never given; and the right server with no `--cacert`,
    since Mozilla's roots, which the image carries, do not include a test's;
  - and the roots counted: 121, as `assets/ca/cacert.pem` holds them.

The authority, the certificates and the servers are made fresh each run
with OpenSSL, and live in a scratch folder.

Usage: run_tls.py IMAGE
"""

import os
import random
import socket
import ssl
import subprocess
import sys
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

PAGE = b"served over TLS to Kosmos\n"

# And a page of many TLS records - 200 KB, 512 bytes to a record - closed as
# soon as it is sent: every record the engine holds when the far end goes
# has to come out, and they did not (`http.lua`, 30 September: gnu.org
# arrived 24 KB of 30).
BIG = bytes(range(256)) * 800


def openssl(*args, cwd):
    subprocess.run(["openssl", *args], cwd=cwd, check=True, capture_output=True)


def pki(work, name="kosmos-test.local"):
    """An authority, a certificate for `name` it signed, the same out of its
    dates, and one another authority signed. The browser's suite asks for
    one for 10.0.2.2, the address it types."""
    for ca in ("ca", "other"):
        openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3",
                "-subj", "/CN=Kosmos test authority " + ca,
                "-addext", "basicConstraints=critical,CA:TRUE",
                "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                "-keyout", ca + ".key", "-out", ca + ".pem", cwd=work)

    openssl("req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=" + name,
            "-keyout", "server.key", "-out", "server.csr", cwd=work)

    with open(os.path.join(work, "ext.cnf"), "w") as f:
        # An address is named as one too: OpenSSL - curl, in JetSki - holds
        # an address only to an IP entry, the TLS Kit to the name.
        address = all(p.isdigit() for p in name.split(".")) and name.count(".") == 3
        f.write("subjectAltName=DNS:" + name + (",IP:" + name if address else "") + "\n"
                "basicConstraints=CA:FALSE\n"
                "keyUsage=critical,digitalSignature,keyEncipherment\n"
                "extendedKeyUsage=serverAuth\n")

    for cert, ca, dates in (("good", "ca", ["-days", "2"]),
                            ("expired", "ca", ["-not_before", "20200101000000Z",
                                               "-not_after", "20201231000000Z"]),
                            ("untrusted", "other", ["-days", "2"])):
        openssl("x509", "-req", "-in", "server.csr", "-CA", ca + ".pem",
                "-CAkey", ca + ".key", "-CAcreateserial", "-extfile", "ext.cnf",
                *dates, "-out", cert + ".pem", cwd=work)

    openssl("x509", "-in", "ca.pem", "-outform", "DER", "-out", "ca.der", cwd=work)


def serve(work, cert):
    """A TLS server on this Mac, on a port of its own; the port."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(os.path.join(work, cert + ".pem"),
                            os.path.join(work, "server.key"))
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("127.0.0.1", 0))
    listener.listen(8)

    def loop():
        while True:
            try:
                raw, _ = listener.accept()
            except OSError:
                return

            try:
                raw.settimeout(30)
                conn = context.wrap_socket(raw, server_side=True)
                asked = b""

                while b"\r\n\r\n" not in asked:
                    piece = conn.recv(4096)

                    if not piece:
                        break

                    asked += piece

                body = BIG if b"GET /big " in asked else PAGE
                head = (b"HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n"
                        b"Content-Length: %d\r\n\r\n" % len(body))

                if body is BIG:
                    # In records of 512 bytes, a write each, and the
                    # connection closed the moment they are sent - without
                    # `unwrap`, which waits for the other side's close and so
                    # never lets the close overtake the records. A server on
                    # the internet does not wait: gnu.org's close arrived
                    # with records still in hand, and a single read after it
                    # took one.
                    conn.sendall(head)

                    for at in range(0, len(body), 512):
                        conn.sendall(body[at:at + 512])

                    conn.close()
                    continue
                else:
                    conn.sendall(head + body)

                try:
                    conn.unwrap()           # a close_notify, as a server should
                except (ssl.SSLError, OSError):
                    pass

                conn.close()
            except (ssl.SSLError, OSError):
                raw.close()                 # a refused handshake: the point

    threading.Thread(target=loop, daemon=True).start()
    return listener.getsockname()[1]


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    work = scratch.directory("tls")
    pki(work)

    good, expired, untrusted = serve(work, "good"), serve(work, "expired"), serve(work, "untrusted")

    #
    # **A session taken back** (`tls_kosmos.c`, `sessions`): a program
    # fetching the same page twice, the second connection offering the
    # session the first made - and the server, whose OpenSSL keeps sessions,
    # taking it, so the second skips the key exchange.
    #
    with open(os.path.join(work, "resume.lua"), "w") as f:
        f.write('local http = use("/Kosmos/Libraries/http.lua")\n'
                'local der = fs.read("/Home/ca.der")\n'
                'local url = "https://10.0.2.2:%d/hello"\n'
                'local o = { name = "kosmos-test.local", anchors = { der } }\n'
                'local _, _, a = http.get(url, o)\n'
                'local _, _, b = http.get(url, o)\n'
                'print("RESU" .. "MED " .. tostring(a and a.resumed) .. " then "'
                ' .. tostring(b and b.resumed))\n'
                # And never a session opened anyway: the untrusted server
                # opened with `anyway`, then asked plainly - which must be
                # refused, not resumed past the check it was never given.
                'local bad = "https://10.0.2.2:%d/hello"\n'
                'local r1 = { http.get(bad, { name = "kosmos-test.local", anyway = true }) }\n'
                'local r2 = { http.get(bad, { name = "kosmos-test.local" }) }\n'
                'print("ANY" .. "WAY " .. tostring(r1[1] ~= nil) .. " then refused "'
                ' .. tostring(r2[1] == nil and r2[3].refused ~= nil))\n' % (good, untrusted))

    disk = os.path.join(work, "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32",
                    os.path.join(work, "ca.der") + ":/Home/ca.der",
                    os.path.join(work, "resume.lua") + ":/Home/resume.lua"],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_network                                      # after the disk
    import run_screenshot as R
    at = "https://10.0.2.2:%d/hello --name %s"
    commands = [
        (at % (good, "kosmos-test.local")) + " --cacert /Home/ca.der",
        (at % (good, "other.local")) + " --cacert /Home/ca.der",
        (at % (expired, "kosmos-test.local")) + " --cacert /Home/ca.der",
        (at % (untrusted, "kosmos-test.local")) + " --cacert /Home/ca.der",
        at % (good, "kosmos-test.local"),
        'print("ANCH" .. "ORS " .. sys.kit("tls").anchors)',
        "--quiet " + (at % (good, "kosmos-test.local")).replace("/hello", "/big")
        + " --cacert /Home/ca.der",
        "/Home/resume.lua",
    ]

    # One command at a time, each read from where it was typed to the line
    # the shell prints when its process ends - not to the next prompt, which
    # an empty line typed after it can print early and put every later
    # answer one command out.
    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, saved + ["-netdev", "user,id=net0",
                               "-device", R.device(image, "net") + ",netdev=net0"])

    try:
        guest = R.Guest(image, 120)
    finally:
        setattr(R, board, saved)

    answers = {}

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        for command in commands:
            line = command if command.startswith(("print", "/")) else "fetch " + command
            mark = len(guest.seen)
            guest.type(line)
            ends = "ANCHORS " if command.startswith("print") else ") ended, code"
            guest.wait_for_line(ends, "answered " + line, since=mark)
            answers[command] = guest.seen[mark:].replace("\r", "")
    except Exception as e:                  # noqa: BLE001 - said below
        answers["error"] = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        guest.close()

    transcript = "".join(answers.values())
    fails = []

    if "error" in answers:
        fails.append("the machine stopped: " + answers["error"])

    def answer_to(fragment):
        return answers.get(fragment[len("fetch "):] if fragment.startswith("fetch ") else fragment, "")

    first = answer_to("fetch " + commands[0])

    if "200 OK" not in first or PAGE.decode().strip() not in first:
        fails.append("the page did not come over TLS: %r" % first[-400:])

    for command, reason, what in (
            (commands[1], "the certificate is for another name", "another name"),
            (commands[2], "the certificate has expired or isn't valid yet", "an expired certificate"),
            (commands[3], "this machine doesn't trust who signed the certificate",
             "an authority it was not given"),
            (commands[4], "this machine doesn't trust who signed the certificate",
             "no --cacert, where Mozilla's roots do not include the test's")):
        said = answer_to("fetch " + command)

        if reason not in said or PAGE.decode().strip() in said:
            fails.append("%s was not refused with %r: %r" % (what, reason, said[-300:]))

    if "ANCHORS 121" not in transcript:
        fails.append("the image did not carry Mozilla's 121 roots: %r"
                     % answers.get(commands[5], "")[-200:])

    big = answer_to("fetch " + commands[6])
    want = len(b"HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n"
               b"Content-Length: %d\r\n\r\n" % len(BIG)) + len(BIG)

    if ("%d bytes" % want) not in big or "ends too early" in big:
        fails.append("a page of many TLS records, closed as soon as it was sent, "
                     "did not come whole: %r" % big[-300:])

    resumed = answers.get("/Home/resume.lua", "")

    if "RESUMED false then true" not in resumed:
        fails.append("the same page fetched twice did not take its session back "
                     "the second time: %r" % resumed[-300:])

    if "ANYWAY true then refused true" not in resumed:
        fails.append("a server opened anyway was not refused when asked again "
                     "plainly - a session opened anyway was kept: %r" % resumed[-300:])

    if " died: " in transcript:
        fails.append("something died: " + transcript[transcript.find(" died: ") - 80:][:300])

    checks = 9

    if fails:
        print("FAIL: %d of %d checks on HTTPS:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        return 1

    print("PASS: %d checks on HTTPS through the TLS Kit (a page fetched whole "
          "from a server on this Mac, and refused for another name, for an "
          "expired certificate, for an authority it was not given, and with no "
          "--cacert against Mozilla's 121 roots; 200 KB of records, closed "
          "as it was sent, whole; a session taken back, and never one opened "
          "anyway)." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
