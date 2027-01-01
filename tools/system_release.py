#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Offers this build's Kosmos to machines that update themselves
(`docs/selfupdate.md` U3).

    python3 tools/system_release.py             beside the packages, in build/packages
    python3 tools/system_release.py --release   in build/kosmos-release, for GitHub, and
                                                the command that puts it there printed

Three files: `kosmos.txt`, what is offered, as a package's facts; `kosmos.sig`, its
signature; and `kosmos.zip`, with the Kosmos, the statement the machine checks before
it writes it, and that one's signature. All are signed with the packages' key
(`tools/packages_release.py`).

Offering is asked for and never part of a build, since every machine served is told.
"""

import hashlib
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import packages as P                                          # noqa: E402
import packages_release as K                                  # noqa: E402


def news(version):
    """The headlines of `version` in the changes, or a plain sentence."""
    path = os.path.join(P.ROOT, "user", "changes", ".".join(version.split(".")[:2]) + ".txt")
    lines, inside = [], False

    with open(path, encoding="utf-8") as f:
        for line in f:
            if line[:1].isdigit():
                inside = line.split()[0] == version
            elif inside and line.strip() and not line.startswith(" "):
                lines.append(line.strip())

    return ". ".join(lines) + "." if lines else "A new version of the system."


def offer(kernel, out, key, version, about):
    """Writes the three files for `kernel`, a path, into `out`."""
    os.makedirs(out, exist_ok=True)

    with open(kernel, "rb") as f:
        body = f.read()

    statement = ("kosmos-system 1\narch x86_64\nversion %s\nbytes %d\nsha256 %s\n"
                 % (version, len(body), hashlib.sha256(body).hexdigest()))

    def signature(text):
        path = os.path.join(out, "signing.tmp")

        with open(path, "w", encoding="utf-8") as f:
            f.write(text)

        signed = K.signfile("sign", key, path)
        os.remove(path)
        return signed + "\n"

    archive = os.path.join(out, "kosmos.zip")

    with zipfile.ZipFile(archive + ".new", "w", zipfile.ZIP_DEFLATED) as z:
        z.write(kernel, "kosmos.bin")
        z.writestr("system.txt", statement)
        z.writestr("system.sig", signature(statement))

    facts = (P.facts_text({"name": "kosmos", "title": "Kosmos", "kind": "system", "about": about,
                           "version": version, "protocols": P.stamp(), "icon": "about", "bytes": len(body)})
             + "%-11s %d\n" % ("zip", os.path.getsize(archive + ".new"))
             + "%-11s %s\n" % ("sha256", P.sha256(archive + ".new")))

    os.replace(archive + ".new", archive)

    for name, text in (("kosmos.txt", facts), ("kosmos.sig", signature(facts))):
        with open(os.path.join(out, name), "w", encoding="utf-8") as f:
            f.write(text)

    return facts


def main():
    release = "--release" in sys.argv[1:]
    kernel = os.path.join(P.ROOT, "build", "x86_64", "kosmos.bin")

    if not os.path.exists(K.KEY):
        print("No key at %s: tools/packages_release.py --new-key makes one." % K.KEY)
        return 1

    if K.known_key() != K.signfile("public", K.KEY):
        print("packages.KEY in user/lib/packages.lua is not this key's public half.")
        return 1

    with open(kernel, "rb") as f:
        if P.version().encode() not in f.read():
            print("%s is not %s: build it first." % (kernel, P.version()))
            return 1

    out = os.path.join(P.ROOT, "build", "kosmos-release" if release else "packages")
    print(offer(kernel, out, K.KEY, P.version(), news(P.version())))

    if release:
        print("To put it on GitHub, as the one every machine is offered:\n\n"
              "    gh release upload kosmos-x86_64 --clobber build/kosmos-release/kosmos.zip "
              "build/kosmos-release/kosmos.txt build/kosmos-release/kosmos.sig")
    return 0


if __name__ == "__main__":
    sys.exit(main())
